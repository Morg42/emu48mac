//
//  emulatedconnection.m
//  emu48
//

#import "emulatedconnection.h"
#import "pch.h"
#import "EMU48.H"
#import "IO.H"
#import "hptext.h"
#import "rpldefs.h"

#define FINISHED            48480017    // on level 1 after a command
#define COMMAND_TIMEOUT     60.0
#define START_TIMEOUT       1.0         // until a key is pressed again
#define IDLE_TIMEOUT        5.0
#define POLL_INTERVAL       0.02
#define IDLE_POLLS          5
#define KEY_ON_IN           0x8000
#define KEY_EVAL_OUT        6
#define KEY_EVAL_IN         8

static void PressKey(UINT out, UINT in)
{
    KeyboardEvent(TRUE, out, in);
    KeyboardEvent(FALSE, out, in);
}

static BOOL IsOn(void) { return 0 != (Chipset.IORam[BITOFFSET] & DON); }

// Runs work on the main thread while the calculator sleeps and its memory is consistent.
// Returns NO without running it if the calculator is not idle.
static BOOL WhileAsleep(void (^work)(void))
{
    __block BOOL done = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        if (SM_RUN != nState || !Chipset.Shutdn || WaitForSleepState())
            return;
        work();
        SwitchToState(SM_RUN);
        while (nState != nNextState)
            Sleep(0);
        done = YES;
    });
    return done;
}

static BOOL WaitUntil(NSTimeInterval seconds, BOOL (^condition)(void))
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: seconds];
    while (!condition())
    {
        if ([deadline timeIntervalSinceNow] < 0)
            return NO;
        [NSThread sleepForTimeInterval: POLL_INTERVAL];
    }
    return YES;
}

static BOOL WaitUntilIdle(void)
{
    __block int asleep = 0;
    return WaitUntil(IDLE_TIMEOUT, ^BOOL{
        asleep = SM_RUN == nState && Chipset.Shutdn ? asleep + 1 : 0;
        return asleep >= IDLE_POLLS;
    });
}


#pragma mark Stack, only while the calculator sleeps

static BOOL PushString(NSData *text)
{
    const DWORD nibbles = 2 * (DWORD)[text length];
    const BYTE *bytes = [text bytes];
    const DWORD address = RPL_CreateTemp(nibbles + 10, TRUE);
    DWORD i;
    if (0 == address)
        return NO;
    NSMutableData *unpacked = [NSMutableData dataWithLength: nibbles];
    BYTE *nibble = [unpacked mutableBytes];
    for (i = 0; i < nibbles; ++i)
        nibble[i] = bytes[i / 2] >> 4 * (i % 2) & 0xF;
    Write5(address, DOCSTR);
    Write5(address + 5, nibbles + 5);
    Nwrite(nibble, address + 10, nibbles);
    RPL_Push(1, address);
    return YES;
}

static NSData *PackedMemory(DWORD address, DWORD nibbles)
{
    NSMutableData *unpacked = [NSMutableData dataWithLength: nibbles + 1];
    NSMutableData *packed = [NSMutableData dataWithLength: (nibbles + 1) / 2];
    BYTE *nibble = [unpacked mutableBytes], *byte = [packed mutableBytes];
    DWORD i;
    Npeek(nibble, address, nibbles);
    for (i = 0; i < nibbles; ++i)
        byte[i / 2] |= nibble[i] << 4 * (i % 2);
    return packed;
}

static double RealAt(DWORD address)
{
    BYTE n[16];
    double mantissa = 0;
    int i, exponent;
    Npeek(n, address + 5, sizeof(n));
    exponent = n[0] + 10 * n[1] + 100 * n[2];
    if (exponent >= 500)
        exponent -= 1000;
    for (i = 3; i < 15; ++i)
        mantissa = mantissa / 10 + n[i];
    return (n[15] ? -mantissa : mantissa) * pow(10, exponent);
}

static NSString *TextAt(DWORD address)
{
    const DWORD prolog = Read5(address);
    if (DOREAL == prolog)
        return [NSString stringWithFormat: @"%.12g", RealAt(address)];
    if (DOCSTR == prolog)
    {
        NSData *text = PackedMemory(address + 10, Read5(address + 5) - 5);
        return [NSString stringWithFormat: @"\"%@\"", StringFromHpText([text bytes], [text length])];
    }
    if (DOIDNT == prolog)
    {
        BYTE length[2];
        Npeek(length, address + 5, 2);
        NSData *name = PackedMemory(address + 7, 2 * (length[0] | length[1] << 4));
        return [NSString stringWithFormat: @"'%@'", StringFromHpText([name bytes], [name length])];
    }
    return @"?";
}

static BOOL IsRealOnLevel(UINT level, double value)
{
    const DWORD address = RPL_Pick(level);
    return address && DOREAL == Read5(address) && value == RealAt(address);
}


@implementation EmulatedConnection

- (BOOL)failWith:(CalculatorErrorCode)code message:(NSString *)message error:(NSError **)error
{
    if (error)
        *error = [NSError errorWithDomain:CalculatorErrorDomain code:code userInfo:(message ? @{NSLocalizedDescriptionKey: message} : nil)];
    return NO;
}

// Lets prepare push objects, runs the command, and hands its results to read before they are
// removed: read gets the number of levels, and runs only if the command succeeded.
- (BOOL)run:(NSString *)command prepare:(BOOL (^)(void))prepare read:(void (^)(UINT levels))read error:(NSError **)error
{
    // OBJ-> runs the text of a string like the command line. The command has a string of its
    // own, so that a syntax error in it is caught, too.
    NSData *text = HpTextFromString(command);
    NSData *caller = HpTextFromString([NSString stringWithFormat: @"IFERR OBJ\u2192 THEN ERRM 1 ELSE 0 END %d", FINISHED]);
    __block BOOL pushed = NO, userMode = NO, failed = NO;
    __block UINT depth = 0;
    __block NSString *message = nil;

    // ON switches the calculator on, or ends a command line or a menu, but it would also stop
    // a program.
    if (SM_RUN != nState || (IsOn() && !WaitUntilIdle()))
        return [self failWith:CalculatorErrorBusy message:nil error:error];
    dispatch_sync(dispatch_get_main_queue(), ^{ PressKey(0, KEY_ON_IN); });
    if (!WaitUntilIdle() || !IsOn())
        return [self failWith:CalculatorErrorBusy message:nil error:error];

    const BOOL ready = WhileAsleep(^{
        depth = RPL_Depth();
        pushed = (nil == prepare || prepare()) && PushString(text) && PushString(caller);
        if (pushed)
            RPL_Push(1, OBJTO);
        else
            RPL_Pop(RPL_Depth() - depth);
        userMode = pushed && RPL_GetSystemFlag(fnUserMode);
        if (userMode)                       // EVAL may have another meaning
            RPL_SetSystemFlag(fnUserMode, FALSE);
    });
    if (!ready || !pushed)
        return [self failWith:(ready ? CalculatorErrorNoMemory : CalculatorErrorBusy) message:nil error:error];

    __block NSDate *pressAgain = nil;
    const BOOL finished = WaitUntil(COMMAND_TIMEOUT, ^BOOL{
        __block BOOL isFinished = NO, isWaiting = NO;
        WhileAsleep(^{
            isWaiting = OBJTO == RPL_Pick(1);
            isFinished = IsRealOnLevel(1, FINISHED);
            if (!isFinished)
                return;
            failed = IsRealOnLevel(2, 1);
            if (failed)
                message = [TextAt(RPL_Pick(3)) retain];
            RPL_Pop(2);
            if (!failed)
                read(RPL_Depth() > depth ? RPL_Depth() - depth : 0);
        });
        if (isWaiting && (nil == pressAgain || [pressAgain timeIntervalSinceNow] < 0))
        {
            dispatch_sync(dispatch_get_main_queue(), ^{ PressKey(KEY_EVAL_OUT, KEY_EVAL_IN); });
            [pressAgain release];
            pressAgain = [[NSDate alloc] initWithTimeIntervalSinceNow: START_TIMEOUT];
        }
        return isFinished;
    });
    [pressAgain release];
    [message autorelease];

    WhileAsleep(^{
        if (RPL_Depth() > depth)
            RPL_Pop(RPL_Depth() - depth);
        if (userMode)
            RPL_SetSystemFlag(fnUserMode, TRUE);
    });
    dispatch_sync(dispatch_get_main_queue(), ^{ PressKey(0, KEY_ON_IN); });     // shows the stack again
    if (!finished)
        return [self failWith:CalculatorErrorBusy message:nil error:error];
    if (failed)
        return [self failWith:CalculatorErrorRefused message:[message stringByTrimmingCharactersInSet: [NSCharacterSet characterSetWithCharactersInString: @"\""]] error:error];
    return YES;
}

- (NSArray<NSString *> *)resultsOfCommand:(NSString *)command error:(NSError **)error
{
    NSMutableArray *results = [NSMutableArray array];
    return [self run:command prepare:nil read:^(UINT levels) {
        UINT level;
        for (level = 1; level <= levels; ++level)
            [results addObject: TextAt(RPL_Pick(level))];
    } error:error] ? results : nil;
}

- (NSData *)fetchFile:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    NSMutableData *file = [NSMutableData dataWithBytes:BINARY_HEADER "R" length:BINARY_HEADER_SIZE];
    return [self run:[NSString stringWithFormat: @"'%@' RCL", name] prepare:nil read:^(UINT levels) {
        const DWORD address = RPL_Pick(1);
        [file appendData: PackedMemory(address, RPL_SkipOb(address) - address)];
    } error:error] ? file : nil;
}

- (BOOL)sendFile:(NSData *)file name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    const BOOL binary = HasPrefix(file, BINARY_HEADER);
    NSData *text = nil;
    if (!binary)
    {
        text = HpObjectTextFromString(StringFromHpText([file bytes], [file length]));
        if (nil == text)
            return [self failWith:CalculatorErrorUnreadable message:nil error:error];
    }
    __block WORD result = S_ERR_NO;
    const BOOL sent = [self run:[NSString stringWithFormat: @"%@ '%@' STO", binary ? @"" : @"OBJ\u2192", name] prepare:^BOOL{
        if (!binary)
            return PushString(text);
        const UINT size = (UINT)[file length];
        NSMutableData *buffer = [NSMutableData dataWithLength: 2 * size];
        memcpy((BYTE *)[buffer mutableBytes] + size, [file bytes], size);
        result = WriteStack(1, [buffer mutableBytes], size);
        return S_ERR_NO == result;
    } read:^(UINT levels) {} error:error];
    return sent || (S_ERR_OBJECT == result && [self failWith:CalculatorErrorUnreadable message:nil error:error]);
}

- (void)close {}
@end
