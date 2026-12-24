//
//  SelfTest.m
//  emu48
//
//  In-process test driver, compiled only into the build made by
//  Tests/selftest.py (EMU48_SELFTEST=1). The regular app contains none of it.
//
//  A background thread plays the user: it queues input through NSApp's event
//  loop and reads results from the emulated calculator's own stack.
//  Prints "PASS <check>" / "FAIL <check>: <detail>" to stdout, then "DONE".
//
//  All runs share the app's preferences; only one of them may remember its
//  calculator there, the others get EMU48_SELFTEST_FORGET=1.
//
//  EMU48_SELFTEST_SCENARIO selects what to run:
//    session  input, live change to every other skin, close with paused debugger
//    close    close a running calculator
//    typing   a series of numbers; the runner stalls the app meanwhile
//    save     input, then quit
//    resume   expects the stack left by "save", changes it, then quits with the
//             debugger open
//    restore  expects the stack left by "save"
//    resumed  expects the stack left by "resume"
//    blank    quit a new calculator without using it
//    second   replace the calculator by a new one and by a saved one, then quit
//    closebutton  close with the window's button, which saves; then click the
//                 Dock icon and expect the stack left by "resume"
//    autosave  input while saving periodically, then end without quitting
//    unsaved   expects no periodic saving
//    held      input, then end during a periodic save with a key held down
//    released  expects the stack and the pending digit left by "held"
//    cpu       run single instructions on the emulated CPU
//    onkey     switch the calculator off and on; the runner stalls the app
//              meanwhile
//    clipboard  paste and copy numbers through a private clipboard
//    sound     play tones and measure them
//    battery   warn about a low battery and stop when it is charged
//    print     print text and the display
//    serial    send and receive text; the runner sends it back reversed
//    unplugged  use the serial port after the runner has unplugged it
//    replugged  the same, after the runner has also plugged it in again
//    kermitsend, kermitreceive  transfer a variable between two calculators
//    transfer  copy files between the Mac and a calculator in SERVER mode
//    transferwindow  the same with the window; its alerts get the first button
//    emulatedplace  the checks of "transfer" without a cable
//    emulatortoserver, server  copy between the emulated calculator and another
//              one with the window
//    lendport  let the Mac use the port that the calculator has open
//    card      create a memory card, attach it and store a number on it
//    cardimport  use the cards of an m48 document and a packed image
//    cardagain  expects the number on the card, then removes the card
//    foreign   expects the stack left by "save" from a file of another emulator
//    foreigncard  the same, with an attached card
//    badskin   change to "missing.kml" next to the open skin, which must fail
//    import    import skins from a folder and a zip archive and use one
//    imported  expects the imported skin after a restart
//    norom     expects an alert that names the missing ROM and where to put it
//    firststart  like "norom", but with the default skin; then adds the ROM,
//                clicks the Dock icon and expects a calculator
//    badrom    expects an alert that the ROM file is not a ROM
//

#ifdef EMU48_SELFTEST

#import "pch.h"
#import "EMU48.H"
#import "IO.H"
#import "DEBUGGER.H"
#import "OPCODES.H"
#import "OPS.H"
#import "CalcAppController.h"
#import "CalcBackend.h"
#import "CalcDebugger.h"
#import "CalcDocument.h"
#import "CalcPrefController.h"
#import "CalcPrefPanelController.h"
#import "CalcView.h"
#import "files.h"
#import "CardImporter.h"
#import "PrinterWindowController.h"
#import "SkinImporter.h"
#import "TransferWindowController.h"
#import "printer.h"
#import "emulatedconnection.h"
#import "serverconnection.h"
#import "serial.h"
#import "sound.h"
#import "stack.h"
#import <objc/runtime.h>

// RPL prologs
#define DOREAL              0x02933
#define DOCOMPLEX           0x02977
#define DOSTRING            0x02A2C
#define DOPROGRAM           0x02D9D
#define DOLIST              0x02A74
#define DOARRAY             0x029E8
#define DOALGEBRAIC         0x02AB8
#define AVMEM               0x807ED     // free memory of an HP 48G, in units of 5 nibbles
#define TAP_HOLD            0.015       // shorter than a human click
#define TAP_GAP             0.060
#define TIMEOUT             8.0

static NSString * const kDigits = @"789456123";

// Position in the HP 48 keyboard matrix, as in a KML "OutIn" line.
typedef struct { unsigned out, in; } MatrixKey;

static const MatrixKey kKeyEnter = {4, 16};
static const MatrixKey kKeyF     = {8, 1};      // menu key below "NO"
static const MatrixKey kKeyOn    = {0, 0x8000};
static const MatrixKey kKeyRightShift = {1, 32};
static const MatrixKey kKeyEval  = {6, 8};

static MatrixKey KeyForDigit(unichar digit)
{
    static const MatrixKey keys[] = {
        {0, 8}, {1, 8}, {1, 4}, {1, 2}, {2, 8}, {2, 4}, {2, 2}, {3, 8}, {3, 4}, {3, 2}
    };
    return keys[digit - '0'];
}

static unsigned short MacKeyCodeForDigit(unichar digit)
{
    static const unsigned short codes[] = {29, 18, 19, 20, 21, 23, 22, 26, 28, 25};
    return codes[digit - '0'];
}


#pragma mark - Reporting

static int gFailures = 0;
static NSString * volatile gExpectedAlert;     // set in scenarios that expect one
static volatile int gAlerts = 0;

static BOOL Check(BOOL ok, NSString *name, NSString *detail)
{
    if (ok)
        printf("PASS %s\n", [name UTF8String]);
    else
        printf("FAIL %s: %s\n", [name UTF8String], [detail UTF8String]);
    fflush(stdout);
    gFailures += !ok;
    return ok;
}

static void Finish(void)
{
    printf("DONE\n");
    fflush(stdout);
    _exit(gFailures ? 1 : 0);
}


#pragma mark - Sound

// Records the sound instead of playing it, at the speed of a real output.
@interface SoundRecorder : NSObject <CalcSoundOutput>
{
    NSMutableData *samples;
    NSDate *start;
}
@end

@implementation SoundRecorder
+ (SoundRecorder *)shared
{
    static SoundRecorder *recorder = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ recorder = [[SoundRecorder alloc] init]; [recorder reset]; });
    return recorder;
}

- (void)reset
{
    @synchronized (self)
    {
        [samples release];
        samples = [[NSMutableData alloc] init];
        [start release];
        start = nil;
    }
}

- (void)playSamples:(const int16_t *)newSamples count:(NSUInteger)count
{
    @synchronized (self)
    {
        if (nil == start)
            start = [[NSDate alloc] init];
        [samples appendBytes:newSamples length:count * sizeof(*newSamples)];
    }
}

- (NSTimeInterval)duration
{
    @synchronized (self) { return (NSTimeInterval)[samples length] / sizeof(int16_t) / SOUND_SAMPLE_RATE; }
}

- (NSTimeInterval)waitingTime
{
    @synchronized (self) { return fmax(0, [self duration] + [start timeIntervalSinceNow]); }
}

- (double)frequency
{
    @synchronized (self)
    {
        const int16_t *sample = [samples bytes];
        const NSUInteger count = [samples length] / sizeof(*sample);
        NSUInteger i, first = 0, last = 0, periods = 0;
        for (i = 1; i < count; ++i)
        {
            if (sample[i - 1] < 0 && sample[i] >= 0)
            {
                if (0 == first)
                    first = i;
                else
                    ++periods;
                last = i;
            }
        }
        return periods ? (double)periods * SOUND_SAMPLE_RATE / (last - first) : 0;
    }
}
@end


#pragma mark - Event loop access

static NSMutableArray *gPendingBlocks;

// Queues block behind all pending user input, like a click or key press.
static void PostToEventLoop(dispatch_block_t block)
{
    @synchronized (gPendingBlocks)
    {
        [gPendingBlocks addObject: [[block copy] autorelease]];
    }
    [NSApp postEvent: [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
                                    modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                          subtype:0 data1:0 data2:0]
             atStart: NO];
}

// Returns NO if the event loop did not get to block within TIMEOUT.
static BOOL RunInEventLoop(dispatch_block_t block)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    PostToEventLoop(^{
        block();
        dispatch_semaphore_signal(done);
    });
    return 0 == dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, TIMEOUT * NSEC_PER_SEC));
}

// Polls condition in the event loop until it holds; NO on timeout or a hung main thread.
static BOOL WaitUntil(BOOL (^condition)(void))
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: TIMEOUT];
    while ([deadline timeIntervalSinceNow] > 0)
    {
        __block BOOL holds = NO;
        if (!RunInEventLoop(^{ holds = condition(); }))
            return NO;
        if (holds)
            return YES;
        [NSThread sleepForTimeInterval: 0.03];
    }
    return NO;
}


#pragma mark - Calculator access (event loop only)

@interface CalcBackend (SelfTest)
- (NSPoint)selfTestCenterOfKey:(MatrixKey)key;
- (NSString *)selfTestKmlPath;
- (NSString *)selfTestKmlName;
- (CalcRect)selfTestBackground;
@end

@implementation CalcBackend (SelfTest)
- (NSPoint)selfTestCenterOfKey:(MatrixKey)key
{
    CalcRect bg = [[state kml] background];
    unsigned i;
    for (i = 0; i < nButtons; ++i)
    {
        KmlButton *b = &pButton[i];
        if (b->nOut == key.out && b->nIn == key.in)
            return NSMakePoint(b->nOx - bg.origin.x + b->nCx * 0.5, b->nOy - bg.origin.y + b->nCy * 0.5);
    }
    return NSMakePoint(-1, -1);
}

- (NSString *)selfTestKmlPath
{
    return [[state kml] kmlPath];
}

- (NSString *)selfTestKmlName
{
    return [[self selfTestKmlPath] lastPathComponent];
}

- (CalcRect)selfTestBackground
{
    return [[state kml] background];
}
@end

static CalcBackend *Backend(void)
{
    return [CalcBackend sharedBackend];
}

// Real number on the given stack level, or NAN if there is none.
static double RealOnLevel(UINT level)
{
    BYTE n[16];
    double mantissa = 0;
    int i, exponent;
    if (RPL_Depth() < level)
        return NAN;
    DWORD address = RPL_Pick(level);
    if (address == 0 || Read5(address) != DOREAL)
        return NAN;
    Npeek(n, address + 5, sizeof(n));
    exponent = n[0] + 10 * n[1] + 100 * n[2];
    if (exponent >= 500)
        exponent -= 1000;
    for (i = 3; i < 15; ++i)
        mantissa = mantissa / 10 + n[i];
    return (n[15] ? -mantissa : mantissa) * pow(10, exponent);
}

static NSString *StackDescription(void)
{
    __block NSString *s = nil;
    if (!RunInEventLoop(^{ s = [[NSString alloc] initWithFormat: @"level 1 = %.12g, level 2 = %.12g", RealOnLevel(1), RealOnLevel(2)]; }))
        return @"main thread does not respond";
    return [s autorelease];
}

static NSString *EngineDescription(void)
{
    __block DWORD pc = 0;
    if (!RunInEventLoop(^{ pc = Chipset.pc; }))
        return [NSString stringWithFormat: @"main thread does not respond, state %u, next %u", nState, nNextState];
    [NSThread sleepForTimeInterval: 0.05];
    return [NSString stringWithFormat: @"state %u, next %u, asleep %d, PC %05X then %05X, timers %X %X, t2 %08X, keys %03X",
            nState, nNextState, Chipset.Shutdn, pc, Chipset.pc, Chipset.IORam[TIMER1_CTRL], Chipset.IORam[TIMER2_CTRL], Chipset.t2, Chipset.in];
}

static BOOL WaitForStack(double level1, double level2)
{
    return WaitUntil(^BOOL{
        return fabs(RealOnLevel(1) - level1) < 0.5 && (isnan(level2) || fabs(RealOnLevel(2) - level2) < 0.5);
    });
}

// The calculator sleeps between key presses, apart from short timer ticks.
static BOOL WaitUntilIdle(void)
{
    __block int asleep = 0;
    return WaitUntil(^BOOL{
        asleep = Chipset.Shutdn ? asleep + 1 : 0;
        return asleep >= 8;
    });
}


#pragma mark - User actions

static void PostMouse(MatrixKey key, BOOL down)
{
    PostToEventLoop(^{
        CalcView *view = [Backend() calcView];
        NSPoint p = [Backend() selfTestCenterOfKey: key];
        p.y = NSHeight([view bounds]) - p.y;
        NSEvent *event = [NSEvent mouseEventWithType:(down ? NSEventTypeLeftMouseDown : NSEventTypeLeftMouseUp)
                                            location:[view convertPoint:p toView:nil]
                                       modifierFlags:0 timestamp:0 windowNumber:[[view window] windowNumber]
                                             context:nil eventNumber:0 clickCount:1 pressure:1];
        if (down) [view mouseDown: event]; else [view mouseUp: event];
    });
}

static void Tap(MatrixKey key)
{
    PostMouse(key, YES);
    [NSThread sleepForTimeInterval: TAP_HOLD];
    PostMouse(key, NO);
    [NSThread sleepForTimeInterval: TAP_GAP];
}

static void TypeKey(unsigned short keyCode, NSString *characters)
{
    void (^key)(BOOL) = ^(BOOL down) {
        CalcView *view = [Backend() calcView];
        NSEvent *event = [NSEvent keyEventWithType:(down ? NSEventTypeKeyDown : NSEventTypeKeyUp)
                                          location:NSZeroPoint modifierFlags:0 timestamp:0
                                      windowNumber:[[view window] windowNumber] context:nil
                                        characters:characters charactersIgnoringModifiers:characters
                                         isARepeat:NO keyCode:keyCode];
        if (down) [view keyDown: event]; else [view keyUp: event];
    };
    PostToEventLoop(^{ key(YES); });
    [NSThread sleepForTimeInterval: TAP_HOLD];
    PostToEventLoop(^{ key(NO); });
    [NSThread sleepForTimeInterval: TAP_GAP];
}

static void TapDigits(NSString *digits)
{
    NSUInteger i;
    for (i = 0; i < [digits length]; ++i)
        Tap(KeyForDigit([digits characterAtIndex: i]));
}


#pragma mark - Checks

static BOOL CheckSingleCalculator(NSString *name)
{
    __block NSUInteger count = 0;
    RunInEventLoop(^{ count = [[[NSDocumentController sharedDocumentController] documents] count]; });
    return Check(count == 1, name, [NSString stringWithFormat: @"%lu calculators are open", (unsigned long)count]);
}

// The HP keeps the time at which timer 2 expires, in 1/8192 s since the year 0.
static void CheckClock(void)
{
    __block double seconds = 0;
    RunInEventLoop(^{
        ULONGLONG ticks = 0;
        int i;
        for (i = 12; i >= 0; --i)
            ticks = ticks << 4 | Chipset.Port0[0x58 + i];
        seconds = ((double)ticks - (int)ReadT2() - 0x0001cf2e8f800000) / 8192;
    });
    double local = [[NSDate date] timeIntervalSince1970] + [[NSTimeZone localTimeZone] secondsFromGMT];
    Check(fabs(seconds - local) < 2, @"clock", [NSString stringWithFormat: @"off by %.1f s", seconds - local]);
}

// The test must not disturb whoever uses the Mac meanwhile.
static BOOL CheckInvisible(void)
{
    __block NSString *visible = nil;
    RunInEventLoop(^{
        for (NSWindow *window in [NSApp windows])
            if ([window isVisible] && ([window alphaValue] > 0 || [window isKeyWindow]))
                visible = [[window description] copy];
    });
    return Check(nil == visible, @"windows stay invisible", visible);
}

static BOOL CheckOpened(void)
{
    BOOL ok = WaitUntil(^BOOL{ return [Backend() isRunning] && nil != [[Backend() calcView] window]; });
    return Check(ok, @"open", @"no running calculator")
        && CheckInvisible()
        && Check(WaitUntilIdle(), @"boot", [@"calculator does not become idle: " stringByAppendingString: EngineDescription()])
        && CheckSingleCalculator(@"one calculator");
}

// Answers the question of a new calculator, which has no memory for the stack until then.
static void DeclineMemoryRecovery(void)
{
    int attempts = 3;
    do
        Tap(kKeyF);
    while (!WaitUntil(^BOOL{ return 0 != Read5(AVMEM); }) && --attempts > 0);
    WaitUntilIdle();
}

static void CheckInput(NSString *skin)
{
    double value = [kDigits doubleValue];
    NSUInteger i;

    TapDigits(kDigits);
    Tap(kKeyEnter);
    Check(WaitForStack(value, NAN), [skin stringByAppendingString: @" mouse input"], StackDescription());

    for (i = [kDigits length]; i-- > 0; )
    {
        unichar c = [kDigits characterAtIndex: i];
        TypeKey(MacKeyCodeForDigit(c), [NSString stringWithCharacters:&c length:1]);
    }
    TypeKey(36, @"\r");
    Check(WaitForStack(321654987, value), [skin stringByAppendingString: @" keyboard input"], StackDescription());
}

// The LCD layer shows more than one color, and the window has the skin's size.
static void CheckDisplay(NSString *skin)
{
    __block NSUInteger colors = 0;
    __block BOOL sizeMatches = NO;
    RunInEventLoop(^{
        CalcView *view = [Backend() calcView];
        CGImageRef image = (CGImageRef)[[[[view subviews] lastObject] layer] contents];
        NSBitmapImageRep *rep = image ? [[[NSBitmapImageRep alloc] initWithCGImage: image] autorelease] : nil;
        NSMutableSet *seen = [NSMutableSet set];
        NSInteger x, y;
        for (y = 0; y < [rep pixelsHigh]; ++y)
            for (x = 0; x < [rep pixelsWide]; ++x)
                [seen addObject: [rep colorAtX:x y:y]];
        colors = [seen count];
        sizeMatches = NSEqualSizes([view bounds].size, [Backend() selfTestBackground].size) && nil != [view mainBitmap];
    });
    Check(colors >= 2, [skin stringByAppendingString: @" display"], [NSString stringWithFormat: @"LCD shows %lu color(s)", (unsigned long)colors]);
    Check(sizeMatches, [skin stringByAppendingString: @" window size"], @"window does not match the skin's background");
}

static NSArray *OtherSkins(void)
{
    NSMutableArray *paths = [NSMutableArray array];
    RunInEventLoop(^{
        CalcPrefController *prefs = [[[CalcPrefController alloc] init] autorelease];
        for (NSDictionary *calc in [prefs calculators])
        {
            NSString *path = [calc objectForKey: @"path"];
            if (![[path lastPathComponent] isEqualToString: [Backend() selfTestKmlName]])
                [paths addObject: path];
        }
    });
    return paths;
}

static void CheckSkinChange(NSString *path)
{
    NSString *skin = [path lastPathComponent];
    NSString *name = [@"change to " stringByAppendingString: skin];
    BOOL returned = RunInEventLoop(^{
        NSMenuItem *item = [[[NSMenuItem alloc] init] autorelease];
        [item setRepresentedObject: path];
        [Backend() changeKml: item];
    });
    if (!Check(returned, name, @"main thread hangs"))
        return;
    Check(WaitUntil(^BOOL{ return [[Backend() selfTestKmlName] isEqualToString: skin]; }), [name stringByAppendingString: @" loads"], @"previous skin is still active");
    Check(WaitForStack(321654987, [kDigits doubleValue]), [name stringByAppendingString: @" keeps stack"], StackDescription());
    CheckDisplay(skin);
    Tap(KeyForDigit('5'));
    Tap(kKeyEnter);
    Check(WaitForStack(5, 321654987), [skin stringByAppendingString: @" input after change"], StackDescription());
    TypeKey(51, @"\177");      // DROP
    Check(WaitForStack(321654987, [kDigits doubleValue]), [skin stringByAppendingString: @" drop"], StackDescription());
}

// Closes the way "Delete" in the save dialog does.
static void CheckClose(NSString *name)
{
    PostToEventLoop(^{
        NSDocument *document = [[[NSDocumentController sharedDocumentController] documents] firstObject];
        [document updateChangeCount: NSChangeCleared];
        [document close];
    });
    Check(WaitUntil(^BOOL{ return ![Backend() isRunning]; }), name, @"calculator does not stop");
}


#pragma mark - Scenarios

static void RunSession(void)
{
    __block NSString *skin = nil;
    if (!CheckOpened())
        return;
    RunInEventLoop(^{ skin = [[Backend() selfTestKmlName] copy]; });
    DeclineMemoryRecovery();
    Check([[SoundRecorder shared] duration] > 0, @"beep after clearing the memory", @"the calculator played no tone");
    CheckClock();
    CheckDisplay(skin);
    CheckInput(skin);
    for (NSString *path in OtherSkins())
        CheckSkinChange(path);
    RunInEventLoop(^{
        [(CalcAppController *)[NSApp delegate] showDebugger: nil];
        [[Backend() debugModel] pause];
    });
    [NSThread sleepForTimeInterval: 0.5];
    CheckInvisible();
    CheckClose(@"close with paused debugger");
}

static void RunTyping(void)
{
    int i;
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    for (i = 10; i < 20; ++i)
    {
        NSString *digits = [NSString stringWithFormat: @"4711%d", i];
        TapDigits(digits);
        Tap(kKeyEnter);
        Check(WaitForStack([digits doubleValue], NAN), [@"typing " stringByAppendingString: digits], StackDescription());
    }
}

#pragma mark - CPU

// Executes one instruction from address on registers filled with a pattern and
// returns the resulting state. Memory and the calculator's state are kept.
static CHIPSET Execute(const BYTE *code, UINT length, DWORD address)
{
    const CHIPSET original = Chipset;
    BYTE saved[32];
    UINT i;
    for (i = 0; i < length; ++i)
    {
        LPBYTE nibble = RMap[(address + i) >> 12] + ((address + i) & 0xFFF);
        saved[i] = *nibble;
        *nibble = code[i];
    }
    LPBYTE registers[] = {Chipset.A, Chipset.B, Chipset.C, Chipset.D, Chipset.R0, Chipset.R1, Chipset.R2, Chipset.R3, Chipset.R4};
    for (i = 0; i < ARRAYSIZEOF(registers) * 16; ++i)
        registers[i / 16][i % 16] = (BYTE)((i * 7 + i / 16) & 0xF);
    Chipset.P = 0;
    Chipset.pc = address;
    PCHANGED;
    EvalOpcode(FASTPTR(address));

    const CHIPSET result = Chipset;
    Chipset = original;
    PCHANGED;
    for (i = 0; i < length; ++i)
        RMap[(address + i) >> 12][(address + i) & 0xFFF] = saved[i];
    return result;
}

static BOOL SameRegisters(const CHIPSET *a, const CHIPSET *b)
{
    return 0 == memcmp(a->A, b->A, 16) && 0 == memcmp(a->B, b->B, 16) && 0 == memcmp(a->C, b->C, 16) && 0 == memcmp(a->D, b->D, 16)
        && 0 == memcmp(a->R0, b->R0, 16) && 0 == memcmp(a->R1, b->R1, 16) && 0 == memcmp(a->R2, b->R2, 16)
        && 0 == memcmp(a->R3, b->R3, 16) && 0 == memcmp(a->R4, b->R4, 16) && a->pc == b->pc;
}

// The CPU ignores one bit of the register number in moves between A or C and
// R0 to R4, so the numbers 5 to 7 mean R1 to R3.
static void CheckRegisterAliases(void)
{
    static const BYTE groups[][5] = {{1, 0}, {1, 1}, {1, 2}, {8, 1, 0xA, 0xF, 0}, {8, 1, 0xA, 0xF, 1}, {8, 1, 0xA, 0xF, 2}};
    static const BYTE numbers[] = {5, 6, 7, 0xD, 0xE, 0xF};
    const DWORD address = 0x80100;
    UINT g, n, wrong = 0;
    for (g = 0; g < ARRAYSIZEOF(groups); ++g)
    {
        const UINT length = g < 3 ? 3 : 6;
        BYTE code[6];
        memcpy(code, groups[g], length - 1);
        for (n = 0; n < ARRAYSIZEOF(numbers); ++n)
        {
            code[length - 1] = numbers[n];
            CHIPSET alias = Execute(code, length, address);
            code[length - 1] = numbers[n] - 4;
            CHIPSET plain = Execute(code, length, address);
            wrong += !SameRegisters(&alias, &plain) || plain.pc != address + length;
        }
    }
    Check(0 == wrong, @"register aliases", [NSString stringWithFormat: @"%u of 36 instructions differ", wrong]);
}

static NSString *Disassemble(const BYTE *code, UINT length, DWORD address)
{
    BYTE saved[16];
    TCHAR text[256] = "";
    Npeek(saved, address, length);
    Nwrite((BYTE *)code, address, length);
    disassemble(address, text, VIEW_SHORT);
    Nwrite(saved, address, length);
    return [NSString stringWithUTF8String: text];
}

static void CheckDisassembler(void)
{
    static const BYTE alias[] = {1, 0, 5}, plain[] = {1, 0, 1};
    NSString *aliasText = Disassemble(alias, sizeof(alias), 0x80100), *plainText = Disassemble(plain, sizeof(plain), 0x80100);
    Check([aliasText length] > 0 && [aliasText isEqualToString: plainText], @"register aliases in the debugger", [NSString stringWithFormat: @"\"%@\" and \"%@\"", aliasText, plainText]);
}

// Loads a constant with an instruction that starts in one page and ends in the
// next one, which is somewhere else in the Mac's memory.
static void CheckPageBoundary(void)
{
    static const BYTE code[] = {3, 0xF, 1, 2, 3, 4, 5, 6, 7, 8, 9, 0xA, 0xB, 0xC, 0xD, 0xE, 0xF, 0};
    static BYTE page[0x1000];
    const DWORD boundary = 0x81000;
    const LPBYTE mapped = RMap[boundary >> 12];
    UINT inside, wrong = 0;
    RMap[boundary >> 12] = page;
    for (inside = 1; inside < sizeof(code); ++inside)
    {
        CHIPSET result = Execute(code, sizeof(code), boundary - inside);
        wrong += 0 != memcmp(result.C, code + 2, 16);
    }
    RMap[boundary >> 12] = mapped;
    Check(0 == wrong, @"instruction across a page boundary", [NSString stringWithFormat: @"%u of %u read wrong data", wrong, inside - 1]);
}

// The power off routine sleeps with interrupts disabled while ON may be held.
static void CheckSleepWithOnKey(void)
{
    static const BYTE code[] = {8, 0, 7};
    const CHIPSET original = Chipset;
    Chipset.Shutdn = FALSE;
    Chipset.IR15X = 0x8000;
    Chipset.inte = FALSE;
    Chipset.IORam[TIMER1_CTRL] &= ~WKE;
    Chipset.IORam[TIMER2_CTRL] &= ~WKE;
    CHIPSET result = Execute(code, sizeof(code), 0x80100);
    Chipset = original;
    Check(result.Shutdn, @"sleep instruction while ON is held", @"the CPU stays awake");
}

// Programs contain such instructions by mistake; the CPU goes on behind them.
static void CheckInvalidInstruction(void)
{
    static const BYTE code[] = {8, 1, 0xB, 0xF};
    const DWORD address = 0x80100;
    CHIPSET result = Execute(code, sizeof(code), address);
    Check(result.pc == address + sizeof(code), @"invalid instruction is skipped", [NSString stringWithFormat: @"PC is %05X", result.pc]);
}

static void RunCpu(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    RunInEventLoop(^{
        SwitchToState(SM_SLEEP);
        CheckRegisterAliases();
        CheckPageBoundary();
        CheckInvalidInstruction();
        CheckDisassembler();
        CheckSleepWithOnKey();
        SwitchToState(SM_RUN);
    });
    __block int late = 0;
    RunInEventLoop(^{
        for (int i = 0; i < 200; ++i)
        {
            SwitchToState(SM_SLEEP);
            SwitchToState(SM_RUN);
            late += SM_RUN != nState;
        }
    });
    Check(0 == late, @"runs after a pause", [NSString stringWithFormat: @"%d of 200 times not yet", late]);
    CheckInput(@"after running instructions:");
}

#pragma mark - Tones

static void TypeLetters(NSString *letters)
{
    static const MatrixKey alpha = {3, 32};
    static const MatrixKey keys[] = {{1, 16}, {8, 16}, {8, 8}, {8, 4}, {8, 2}, {8, 1}, {2, 16}, {7, 16}, {7, 8}, {7, 4}, {7, 2}, {7, 1}, {0, 16}, {6, 16}, {6, 8}, {6, 4}};
    NSUInteger i;
    Tap(alpha);
    Tap(alpha);
    for (i = 0; i < [letters length]; ++i)
        Tap(keys[[letters characterAtIndex: i] - 'A']);
}

// Plays a tone with the command BEEP and compares it with what was asked for.
static void CheckTone(int frequency, int tenths)
{
    static const MatrixKey space = {0, 2}, point = {0, 4};
    SoundRecorder *recorder = [SoundRecorder shared];
    TapDigits([NSString stringWithFormat: @"%d", frequency]);
    Tap(space);
    Tap(point);
    TapDigits([NSString stringWithFormat: @"%d", tenths]);
    TypeLetters(@"BEEP");
    [recorder reset];
    NSDate *start = [NSDate date];
    Tap(kKeyEnter);
    WaitUntil(^BOOL{ return [recorder duration] > 0; });
    WaitUntilIdle();
    const NSTimeInterval elapsed = -[start timeIntervalSinceNow];
    NSString *name = [NSString stringWithFormat: @"%d Hz for 0.%d s", frequency, tenths];
    NSString *detail = [NSString stringWithFormat: @"%.1f Hz for %.3f s within %.3f s", [recorder frequency], [recorder duration], elapsed];
    const BOOL ok = fabs([recorder frequency] / frequency - 1) < 0.03 && fabs([recorder duration] / (tenths * 0.1) - 1) < 0.05
        && elapsed > tenths * 0.1 - 0.1;
    Check(ok, name, detail);
}

// Plays silence through the real output, again after it went idle.
static void CheckAudioOutput(void)
{
    static const int16_t silence[SOUND_SAMPLE_RATE / 2];
    CalcAudioOutput *output = [[CalcAudioOutput alloc] init];
    int i;
    if (!Check(nil != output, @"audio output", @"cannot be opened"))
        return;
    for (i = 1; i <= 2; ++i)
    {
        NSDate *start = [NSDate date];
        [output playSamples:silence count:ARRAYSIZEOF(silence)];
        while ([output waitingTime] > 0 && [start timeIntervalSinceNow] > -TIMEOUT)
            [NSThread sleepForTimeInterval: 0.005];
        const NSTimeInterval elapsed = -[start timeIntervalSinceNow];
        Check(elapsed > 0.3 && elapsed < 1.5, [NSString stringWithFormat: @"audio output plays, round %d", i], [NSString stringWithFormat: @"0.5 s took %.2f s", elapsed]);
        [NSThread sleepForTimeInterval: 1.3];
    }
    [output release];
}

static void RunSound(void)
{
    if (!CheckOpened())
        return;
    CheckAudioOutput();
    DeclineMemoryRecovery();
    CheckTone(440, 5);
    CheckTone(1000, 3);
    CheckTone(2000, 9);
    CheckInput(@"after tones:");
}


#pragma mark - Clipboard

// The names of pasteboardWithUniqueName are the same in test apps that run at once.
static NSPasteboard *PrivatePasteboard(void)
{
    return [NSPasteboard pasteboardWithName: [[NSUUID UUID] UUIDString]];
}

static DWORD PrologOnLevel1(void)
{
    __block DWORD prolog = 0;
    WaitUntilIdle();
    RunInEventLoop(^{ prolog = RPL_Depth() > 0 ? Read5(RPL_Pick(1)) : 0; });
    return prolog;
}

// Drops a file with this content on the calculator.
static DWORD Drop(NSData *content)
{
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
    [content writeToFile:path atomically:YES];
    RunInEventLoop(^{
        NSPasteboard *pasteboard = PrivatePasteboard();
        [pasteboard declareTypes:@[NSFilenamesPboardType] owner:nil];
        [pasteboard setPropertyList:@[path] forType:NSFilenamesPboardType];
        [[[[CalcStack alloc] init] autorelease] pasteFromPasteboard: pasteboard];
        [pasteboard releaseGlobally];
    });
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    return PrologOnLevel1();
}

// Pastes text and returns the prolog of the new object on level 1.
static DWORD Paste(NSString *text)
{
    __block DWORD prolog = 0;
    RunInEventLoop(^{
        NSPasteboard *pasteboard = PrivatePasteboard();
        [pasteboard declareTypes:@[NSPasteboardTypeString] owner:nil];
        [pasteboard setString:text forType:NSPasteboardTypeString];
        [[[[CalcStack alloc] init] autorelease] pasteFromPasteboard: pasteboard];
        [pasteboard releaseGlobally];
        prolog = RPL_Depth() > 0 ? Read5(RPL_Pick(1)) : 0;
    });
    return prolog;
}

// Text that copying level 1 puts on the clipboard.
static NSString *Copy(void)
{
    __block NSString *text = nil;
    RunInEventLoop(^{
        NSPasteboard *pasteboard = PrivatePasteboard();
        CalcStack *stack = [[[CalcStack alloc] initWithError: NULL] autorelease];
        [stack copyToPasteboard: pasteboard];
        text = [[pasteboard stringForType: NSPasteboardTypeString] copy];
        [pasteboard releaseGlobally];
    });
    return [text autorelease];
}

static void CheckPasteAndCopy(NSString *pasted, DWORD type, NSString *copied)
{
    DWORD prolog = Paste(pasted);
    NSString *text = Copy();
    Check(prolog == type && [text isEqualToString: copied], [NSString stringWithFormat: @"paste \"%@\"", pasted],
          [NSString stringWithFormat: @"object %05X instead of %05X, copied as \"%@\" instead of \"%@\"", prolog, type, text, copied]);
}

// System flag -51 selects the comma as fraction mark.
static void SetFractionMark(BOOL comma)
{
    RunInEventLoop(^{
        SwitchToState(SM_SLEEP);
        RPL_SetSystemFlag(51, comma);
        SwitchToState(SM_RUN);
    });
}

// The calculator stores its own character codes, which its ROM lists in order.
static void CheckSpecialCharacters(void)
{
    static const BYTE codes[] = {0xAB, ' ', 0x8D, ' ', 'x', ' ', '\'', 0x83, '(', 'x', 0xB2, '+', 0x87, ')', '\'', ' ', 0xBB, 0x81, 0x9F, 0xE4, 0xDF, '\n', '?'};
    NSString * const text = @"\u00AB \u2192 x '\u221A(x\u00B2+\u03C0)' \u00BBx\u0304\u221E\u00E4\u00DF\n";
    NSMutableData *stored = [NSMutableData data];
    DWORD prolog = Paste([text stringByAppendingString: @"\u20AC"]);
    RunInEventLoop(^{
        DWORD address = RPL_Pick(1) + 5;
        DWORD end = address + Read5(address);
        for (address += 5; address < end; address += 2)
        {
            BYTE code = Read2(address);
            [stored appendBytes:&code length:1];
        }
    });
    Check(prolog == DOSTRING && [stored isEqualToData: [NSData dataWithBytes:codes length:sizeof(codes)]], @"paste special characters", [stored description]);
    NSString *copied = Copy();
    Check([copied isEqualToString: [text stringByAppendingString: @"?"]], @"copy special characters", copied);
}

static void CheckType(DWORD prolog, DWORD expected, NSString *name)
{
    Check(prolog == expected, name, [NSString stringWithFormat: @"object %05X instead of %05X", prolog, expected]);
}

static void CheckObjects(void)
{
    NSString *transfer = @"%%HP: T(3)A(D)F(.);\r\n\\<< 3 \\-> x\r\n  \\<< x SQ 1 + \\>>\r\n\\>>\r\n";
    CheckType(Paste(@"\u00AB 1 2 + \u00BB"), DOPROGRAM, @"paste a program");
    Tap(kKeyEval);
    Check(WaitForStack(3, NAN), @"run the pasted program", StackDescription());
    CheckType(Paste(transfer), DOPROGRAM, @"paste a program in transfer notation");
    Tap(kKeyEval);
    Check(WaitForStack(10, 3), @"run the program in transfer notation", StackDescription());
    CheckType(Paste(@"{ 1 \"a}\" { 2 } }"), DOLIST, @"paste a list");
    CheckType(Paste(@"{ S\n\\<< 1\n\\>> 31.2 }"), DOLIST, @"paste a list with programs in transfer notation");
    __block DWORD program = 0;
    RunInEventLoop(^{ program = Read5(RPL_Pick(1) + 5 + 5 + 2 + 2 + 0); });
    CheckType(program, DOPROGRAM, @"the program in the list");
    CheckType(Paste(@"[ 1 2 3 ]"), DOARRAY, @"paste an array");
    CheckType(Paste(@"'X^2+1'"), DOALGEBRAIC, @"paste an expression");
    CheckType(Paste(@"4 5 +"), DOSTRING, @"commands stay text");
    CheckType(Paste(@"'X' 7 'Y'"), DOSTRING, @"several objects stay text");
    CheckType(Paste(@"\u00AB 1 \u00BB EVAL \u00AB 2 \u00BB"), DOSTRING, @"commands between programs stay text");
    CheckType(Paste(@"\u00AB 1 FOR \u00BB"), DOSTRING, @"a program with an error stays text");
    CheckType(Drop([transfer dataUsingEncoding: NSUTF8StringEncoding]), DOPROGRAM, @"drop a text file");
    CheckType(Drop([@"\u00AB \u221A \u00BB" dataUsingEncoding: NSUTF8StringEncoding]), DOPROGRAM, @"drop a UTF-8 text file");
    CheckType(Drop([NSData dataWithBytes:"\xAB \x83 \xBB" length:5]), DOPROGRAM, @"drop a text file of the calculator");

    // EVAL has another meaning in user mode here.
    Paste(@"\u00AB \u00AB 99 \u00BB 33.1 ASN -62 SF \u00BB");
    Tap(kKeyEval);
    CheckType(Paste(@"\u00AB 1 2 + \u00BB"), DOPROGRAM, @"paste a program in user mode");
    Tap(kKeyEval);
    Check(WaitForStack(99, NAN), @"user mode stays on", StackDescription());
    RunInEventLoop(^{
        SwitchToState(SM_SLEEP);
        RPL_SetSystemFlag(62, FALSE);
        SwitchToState(SM_RUN);
    });
    Paste(@"\u00AB 1 2 + \u00BB");

    __block NSData *object = nil;
    RunInEventLoop(^{ object = [[[[[CalcStack alloc] initWithError: NULL] autorelease] objectRepresentation] copy]; });
    Paste(@"0");
    CheckType(Drop(object), DOPROGRAM, @"drop an object file");
    [object release];
}

static void RunClipboard(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    NSArray *numbers = @[
        @[@"48", @"48"], @[@"-3.14159265359", @"-3.14159265359"], @[@"0", @"0"], @[@"0.00012", @"0.00012"],
        @[@"123456789012", @"123456789012"], @[@"1.23456789012E12", @"1.23456789012E12"], @[@"1.23456789012E14", @"1.23456789012E14"],
        @[@"1E50", @"1.E50"], @[@"-2.5E-30", @"-2.5E-30"], @[@"9.99999999999E499", @"9.99999999999E499"],
        @[@" 42\n", @"42"], @[@"3,5", @"3.5"], @[@"1,234.5", @"1234.5"], @[@"1.234,5", @"1234.5"], @[@"1.234.567,5", @"1234567.5"]];
    for (NSArray *number in numbers)
        CheckPasteAndCopy(number[0], DOREAL, number[1]);
    CheckPasteAndCopy(@"(1.5,-2E20)", DOCOMPLEX, @"(1.5,-2.E20)");
    CheckPasteAndCopy(@"1.2.3", DOSTRING, @"1.2.3");
    CheckPasteAndCopy(@"HP 48GX", DOSTRING, @"HP 48GX");
    CheckSpecialCharacters();
    CheckObjects();
    SetFractionMark(YES);
    CheckPasteAndCopy(@"3.5", DOREAL, @"3,5");
    CheckPasteAndCopy(@"(1,5;-2)", DOCOMPLEX, @"(1,5;-2)");
}

static BOOL WaitForDisplay(BOOL on)
{
    return WaitUntil(^BOOL{ return on == (0 != (Chipset.IORam[BITOFFSET] & DON)); });
}

static void RunOnKey(void)
{
    int i;
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"before ON:");
    for (i = 1; i <= 5; ++i)
    {
        NSString *round = [NSString stringWithFormat: @" %d", i];
        WaitUntilIdle();
        Tap(kKeyRightShift);
        Tap(kKeyOn);
        if (!Check(WaitForDisplay(NO), [@"switch off" stringByAppendingString: round], EngineDescription()))
            return;
        WaitUntilIdle();
        Tap(kKeyOn);
        if (!Check(WaitForDisplay(YES), [@"switch on" stringByAppendingString: round], EngineDescription()))
            return;
    }
    Check(WaitForStack(321654987, [kDigits doubleValue]), @"stack after switching off and on", StackDescription());
}

// Titles of a menu in the menu bar; a group in brackets is a submenu's.
static NSString *MenuDescription(NSMenu *menu)
{
    NSMutableArray *titles = [NSMutableArray array];
    if ([[menu delegate] respondsToSelector: @selector(menuNeedsUpdate:)])
        [[menu delegate] menuNeedsUpdate: menu];
    for (NSMenuItem *item in [menu itemArray])
    {
        if ([item isHidden] || [item isSeparatorItem] || [item isAlternate])    // AppKit adds alternates
            continue;
        NSString *title = [item state] ? [[item title] stringByAppendingString: @"*"] : [item title];
        [titles addObject: [item submenu] ? [NSString stringWithFormat: @"%@ [%@]", title, MenuDescription([item submenu])] : title];
    }
    return [titles componentsJoinedByString: @", "];
}

static void CheckMenus(void)
{
    __block NSString *file = nil, *calc = nil;
    RunInEventLoop(^{
        for (NSMenuItem *item in [[NSApp mainMenu] itemArray])
        {
            if ([[[item submenu] title] isEqualToString: @"File"])
                file = [MenuDescription([item submenu]) retain];
            if ([[[item submenu] title] isEqualToString: @"Calc"])
                calc = [MenuDescription([item submenu]) retain];
        }
    });
    Check([file hasPrefix: @"Switch Calculator ["] && [file hasSuffix: @"Empty Calculator, Choose File…], Close, Save State, Save State As…, Import Object…, Export Object…, Page Setup..., Print..."], @"File menu", file);
    // The check mark needs a skin that is in the list.
    NSString *mark = [[[Backend() selfTestKmlPath] stringByStandardizingPath] hasPrefix: [[NSBundle mainBundle] bundlePath]] ? @"*" : @"";
    NSString *start = [NSString stringWithFormat: @"Backup, Restore, Change Skin [Eric's Real 48GX for 800x600, Jemac's Gx%@], Import Skin…, Serial Port [None*", mark];
    Check([calc hasPrefix: start] && [calc hasSuffix: @"], Transfer\u2026, Printer, Reset"], @"Calc menu", calc);
}

static void RunClose(void)
{
    if (!CheckOpened())
        return;
    CheckMenus();
    CheckClose(@"close");
}

// Quits like the menu item; the process exits through NSApp from here on.
static void QuitApp(void)
{
    printf("DONE\n");
    fflush(stdout);
    PostToEventLoop(^{ [NSApp terminate: nil]; });
    [NSThread sleepForTimeInterval: TIMEOUT];
    Check(NO, @"quit", @"app does not terminate");
}

static void RunSave(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"save");
    QuitApp();
}

static void RunRestore(void)
{
    if (!CheckOpened())
        return;
    Check(WaitForStack(321654987, [kDigits doubleValue]), @"restore keeps stack", StackDescription());
    CheckClock();
}

static void RunResume(void)
{
    RunRestore();
    if (gFailures)
        return;
    Tap(KeyForDigit('5'));
    Tap(kKeyEnter);
    Check(WaitForStack(5, 321654987), @"input after restore", StackDescription());
    // Leaves window state behind for AppKit to restore at the next start.
    RunInEventLoop(^{ [(CalcAppController *)[NSApp delegate] showDebugger: nil]; });
    QuitApp();
}

static void RunResumed(void)
{
    if (CheckOpened())
        Check(WaitForStack(5, 321654987), @"second restore keeps stack", StackDescription());
}

static NSUInteger CountSavedCalculators(void)
{
    NSString *folder = [[[CalcDocument defaultFileURL] path] stringByDeletingLastPathComponent];
    return [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL] count];
}

// Titles in File > Switch Calculator, with a star at the one with the check mark.
static NSArray *CalculatorMenu(void)
{
    NSMutableArray *titles = [NSMutableArray array];
    RunInEventLoop(^{
        NSMenu *menu = [[[[[NSApp mainMenu] itemAtIndex: 1] submenu] itemWithTitle: @"Switch Calculator"] submenu];
        [[menu delegate] menuNeedsUpdate: menu];
        for (NSMenuItem *item in [menu itemArray])
            [titles addObject: [[item title] stringByAppendingString: [item state] ? @"*" : @""]];
    });
    return titles;
}

// Name of the open calculator's file. Event loop only.
static NSString *OpenCalculatorName(void)
{
    NSURL *file = [[[[NSDocumentController sharedDocumentController] documents] firstObject] fileURL];
    return [Backend() isRunning] ? [[file lastPathComponent] stringByDeletingPathExtension] : nil;
}

static void ChooseCalculator(NSString *title)
{
    RunInEventLoop(^{
        NSMenu *menu = [[[[[NSApp mainMenu] itemAtIndex: 1] submenu] itemWithTitle: @"Switch Calculator"] submenu];
        [[menu delegate] menuNeedsUpdate: menu];
        [menu performActionForItemAtIndex: [menu indexOfItemWithTitle: title]];
    });
}

// The engine runs one calculator, so another one replaces it.
static void RunSecond(void)
{
    __block NSDocument *second = nil;
    __block NSError *problem = nil;
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"first calculator:");

    // AppKit may ask for this late, after restoring window state.
    RunInEventLoop(^{ [(CalcAppController *)[NSApp delegate] applicationOpenUntitledFile: NSApp]; });
    CheckSingleCalculator(@"late request for a calculator");

    // Command-N opens an empty calculator in the same skin.
    const NSUInteger saved = CountSavedCalculators();
    __block BOOL hasKey = NO;
    RunInEventLoop(^{
        NSMenuItem *skin = [[[NSMenuItem alloc] init] autorelease];
        [skin setRepresentedObject: [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent: @"Calculators/real48gx.kml"]];
        [Backend() changeKml: skin];
        hasKey = [[NSApp mainMenu] performKeyEquivalent: [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
            timestamp:0 windowNumber:0 context:nil characters:@"n" charactersIgnoringModifiers:@"n" isARepeat:NO keyCode:45]];
    });
    Check(hasKey, @"key for an empty calculator", @"the menu does not know it");
    Check(WaitUntil(^BOOL{ return [Backend() isRunning] && CountSavedCalculators() > saved && [[Backend() selfTestKmlName] isEqualToString: @"real48gx.kml"]; }), @"empty calculator replaces the open one", @"it does not");
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    Check(WaitUntil(^BOOL{ return 0 == RPL_Depth(); }), @"new calculator is empty", StackDescription());
    Check(CountSavedCalculators() == saved + 1, @"replaced calculator is saved", [NSString stringWithFormat: @"%lu files, %lu before", (unsigned long)CountSavedCalculators(), (unsigned long)saved]);

    __block NSURL *file = nil;
    RunInEventLoop(^{ file = [[(CalcDocumentController *)[NSDocumentController sharedDocumentController] lastCalculatorURL] retain]; });

    // As when double-clicking a file in the Finder: first one that is none, then the first calculator.
    NSURL *broken = [NSURL fileURLWithPath: [NSHomeDirectory() stringByAppendingPathComponent: @"broken.e48"]];
    [@"no calculator" writeToURL:broken atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    TapDigits(@"5");
    Tap(kKeyEnter);
    WaitForStack(5, NAN);
    RunInEventLoop(^{
        [[NSDocumentController sharedDocumentController] openDocumentWithContentsOfURL:broken display:YES completionHandler:^(NSDocument *document, BOOL wasOpen, NSError *error) { problem = [error retain]; }];
    });
    Check(WaitUntil(^BOOL{ return nil != problem && [Backend() isRunning]; }), @"calculator comes back if another cannot be opened", [problem description]);
    if (!CheckOpened())
        return;
    Check(WaitForStack(5, NAN), @"stack of the calculator that came back", StackDescription());

    // Back to the first one with the menu, then to a copy in another folder.
    NSString *name = [[file lastPathComponent] stringByDeletingPathExtension];
    NSArray *menu = CalculatorMenu();
    Check([menu containsObject: name] && [menu[0] hasSuffix: @"*"] && [[menu subarrayWithRange: NSMakeRange([menu count] - 2, 2)] isEqualToArray: @[@"Empty Calculator", @"Choose File…"]],
          @"menu lists saved calculators", [menu description]);
    ChooseCalculator(name);
    Check(WaitUntil(^BOOL{ return [OpenCalculatorName() isEqualToString: name]; }), @"switch to a saved calculator", [CalculatorMenu() description]);
    if (!CheckOpened())
        return;
    Check(WaitForStack(321654987, [kDigits doubleValue]), @"stack of the first calculator", StackDescription());
    NSURL *elsewhere = [NSURL fileURLWithPath: [NSHomeDirectory() stringByAppendingPathComponent: @"Elsewhere.e48"]];
    [[NSFileManager defaultManager] copyItemAtURL:file toURL:elsewhere error:NULL];
    RunInEventLoop(^{
        [[NSDocumentController sharedDocumentController] openDocumentWithContentsOfURL:elsewhere display:YES completionHandler:^(NSDocument *document, BOOL wasOpen, NSError *error) { second = document; }];
    });
    WaitUntil(^BOOL{ return nil != second; });
    if (!CheckOpened())
        return;
    Check([CalculatorMenu() containsObject: @"Elsewhere*"], @"menu lists a calculator from another folder", [CalculatorMenu() description]);
    ChooseCalculator(name);
    WaitUntil(^BOOL{ return [OpenCalculatorName() isEqualToString: name]; });
    if (!CheckOpened())
        return;
    Check([CalculatorMenu() containsObject: @"Elsewhere"], @"menu remembers it", [CalculatorMenu() description]);
    [[NSFileManager defaultManager] removeItemAtURL:elsewhere error:NULL];
    Check(![CalculatorMenu() containsObject: @"Elsewhere"], @"menu forgets a deleted file", [CalculatorMenu() description]);
    QuitApp();
}

// The event that the Dock sends to a running app.
static void ClickDockIcon(void)
{
    RunInEventLoop(^{
        NSAppleEventDescriptor *event = [NSAppleEventDescriptor appleEventWithEventClass:kCoreEventClass eventID:kAEReopenApplication
            targetDescriptor:[NSAppleEventDescriptor currentProcessDescriptor] returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
        [event sendEventWithOptions:NSAppleEventSendNoReply timeout:TIMEOUT error:NULL];
    });
}

static void RunCloseButton(void)
{
    if (!CheckOpened())
        return;
    PostToEventLoop(^{ [[[Backend() calcView] window] performClose: nil]; });
    if (!Check(WaitUntil(^BOOL{ return ![Backend() isRunning] && 0 == [[[NSDocumentController sharedDocumentController] documents] count]; }),
               @"close button", @"calculator does not close"))
        return;
    ClickDockIcon();
    if (!CheckOpened())
        return;
    Check(WaitForStack(5, 321654987), @"Dock click brings the calculator back", StackDescription());
    ClickDockIcon();
    CheckSingleCalculator(@"Dock click with an open calculator");
}

static NSDate *SavedDate(void)
{
    __block NSURL *file = nil;
    NSDate *date = nil;
    RunInEventLoop(^{ file = [[[[[NSDocumentController sharedDocumentController] documents] firstObject] fileURL] copy]; });
    [file removeAllCachedResourceValues];
    [file getResourceValue:&date forKey:NSURLContentModificationDateKey error:NULL];
    [file release];
    return date;
}

// Two saves, because the first one may have started before the call.
static void CheckPeriodicSave(NSString *name)
{
    int saves = 0;
    NSDate *last = SavedDate();
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: TIMEOUT];
    while (saves < 2 && [deadline timeIntervalSinceNow] > 0)
    {
        NSDate *date = SavedDate();
        if (date && ![date isEqualToDate: last])
        {
            last = date;
            ++saves;
        }
        [NSThread sleepForTimeInterval: 0.03];
    }
    Check(saves == 2, name, [NSString stringWithFormat: @"%d of 2 saves", saves]);
}

static void RunAutoSave(void)
{
    NSUInteger before = CountSavedCalculators();
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckPeriodicSave(@"periodic save");
    CheckInput(@"while saving:");
    CheckClock();

    RunInEventLoop(^{
        [(CalcAppController *)[NSApp delegate] showDebugger: nil];
        [[Backend() debugModel] pause];
    });
    [NSThread sleepForTimeInterval: 0.3];
    DWORD pausedAt = Chipset.pc;
    CheckPeriodicSave(@"periodic save with paused debugger");
    Check(nDbgState == DBG_STEPINTO && Chipset.pc == pausedAt, @"debugger stays paused",
          [NSString stringWithFormat: @"state %d, moved from %05X to %05X", nDbgState, pausedAt, Chipset.pc]);
    Check(CountSavedCalculators() == before + 1, @"periodic saves share one file",
          [NSString stringWithFormat: @"%lu files, %lu before", (unsigned long)CountSavedCalculators(), (unsigned long)before]);
}

static void RunHeld(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"before holding a key:");
    PostMouse(KeyForDigit('5'), YES);
    CheckPeriodicSave(@"periodic save with a key held down");
}

static void RunReleased(void)
{
    if (!CheckOpened())
        return;
    Tap(kKeyEnter);
    Check(WaitForStack(5, 321654987), @"input after a key was held down", StackDescription());
}

static void RunUnsaved(void)
{
    if (!CheckOpened())
        return;
    [NSThread sleepForTimeInterval: 1.5];
    Check(nil == SavedDate() && 0 == CountSavedCalculators(), @"no periodic save", @"a file was written");
}

#pragma mark - Battery

extern NSTimeInterval batteryCheckInterval;

static BOOL WaitForAlertSign(BOOL on)
{
    return WaitUntil(^BOOL{ return on == (0 != (Chipset.IORam[0x0B] & 8)); });
}

static void RunBattery(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"with a good battery:");
    Check(WaitForAlertSign(NO), @"no warning", @"the alert sign is on");
    batteryCheckInterval = 0;
    [[NSUserDefaults standardUserDefaults] setVolatileDomain:@{@"SimulateLowBattery": @YES} forName:NSArgumentDomain];
    TapDigits(@"5");
    Tap(kKeyEnter);
    Check(WaitForAlertSign(YES), @"warning about a low battery", @"the alert sign is off");
    Check(WaitForStack(5, 321654987), @"input with a low battery", StackDescription());
    [[NSUserDefaults standardUserDefaults] setVolatileDomain:@{} forName:NSArgumentDomain];
    Tap(kKeyRightShift);
    Tap(kKeyOn);
    WaitForDisplay(NO);
    WaitUntilIdle();
    Tap(kKeyOn);
    Check(WaitForAlertSign(NO), @"no warning with a charged battery", @"the alert sign stays on");
}


#pragma mark - Serial port

static NSString *RunProgram(NSString *program)
{
    Paste(program);
    Tap(kKeyEval);
    WaitUntilIdle();
    return Copy();
}

static void RunSerial(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    // XMIT returns 1 if the string was sent, SRECV the text and 1.
    NSString *sent = RunProgram(@"\u00AB \"Hello from an HP 48\" XMIT \u00BB");
    Check([sent isEqualToString: @"1"], @"send text", sent);
    RunProgram(@"\u00AB DROP 5 STIME 19 SRECV \u00BB");
    Check(WaitForStack(1, NAN), @"receive text", StackDescription());
    NSString *received = RunProgram(@"\u00AB DROP CLOSEIO \u00BB");
    Check([received isEqualToString: @"84 PH na morf olleH"], @"received text", received);
    CheckInput(@"after the transfer:");

    __block NSArray *titles = nil;
    RunInEventLoop(^{
        NSMenu *menu = [[[NSMenu alloc] init] autorelease];
        [(CalcAppController *)[NSApp delegate] menuNeedsUpdate: menu];
        NSMutableArray *found = [NSMutableArray array];
        for (NSMenuItem *item in [menu itemArray])
            if ([item state])
                [found addObject: [item title]];
        titles = [found retain];
    });
    NSString *port = [[[NSUserDefaults standardUserDefaults] stringForKey: @"SerialPort"] lastPathComponent];
    Check(1 == [titles count] && [titles[0] hasPrefix: port], @"chosen port in the menu", [titles description]);
}

static void RunUnplugged(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    RunProgram(@"\u00AB \"Hello from an HP 48\" XMIT DROP 1 WAIT \"nobody listens\" XMIT DROP CLOSEIO 66 \u00BB");
    Check(WaitForStack(66, NAN), @"close an unplugged port", EngineDescription());
    CheckInput(@"after unplugging:");
}

static void RunReplugged(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    RunProgram(@"\u00AB \"Hello from an HP 48\" XMIT DROP 2 WAIT \"Back on an HP 48\" XMIT DROP 5 STIME 16 SRECV \u00BB");
    Check(WaitForStack(1, NAN), @"receive from a port that came back", StackDescription());
    NSString *received = RunProgram(@"\u00AB DROP CLOSEIO \u00BB");
    Check([received isEqualToString: @"84 PH na no kcaB"], @"text from a port that came back", received);
}

static void RunKermitSend(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    RunProgram(@"\u00AB \"\" 1 200 FOR i i + NEXT 'K' STO 'K' SEND CLOSEIO 77 \u00BB");
    Check(WaitForStack(77, NAN), @"Kermit SEND", StackDescription());
}

static void RunKermitReceive(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    RunProgram(@"\u00AB RECV CLOSEIO K SIZE \u00BB");
    Check(WaitForStack(492, NAN), @"Kermit RECV", StackDescription());
}

static NSData *Latin1(NSString *text)
{
    return [text dataUsingEncoding: NSISOLatin1StringEncoding];
}

// Leaves numbers on the stack, unusual flags and a directory with many variables. The
// calculator runs command at the end.
static void PrepareCalculator(NSString *command)
{
    Paste([NSString stringWithFormat: @"\u00AB 'MANY' CRDIR MANY 1 120 FOR i i \"V\" i 1000 + \u2192STR + OBJ\u2192 STO NEXT HOME 11 22 1 'A' STO 2 FIX -51 SF %@ \u00BB", command]);
    Tap(kKeyEval);
    [NSThread sleepForTimeInterval: 4];
}

static void CheckUserFlags(void)
{
    NSString *flags = RunProgram(@"\u00AB -35 FS? -36 FS? OR 1 2 / + \u2192STR \u00BB");
    Check([flags isEqualToString: @"0,50"], @"flags of the user", flags);
}

// Everything a place can do. Only a slow one can be interrupted.
static BOOL CheckCalculatorPlace(CalculatorPlace *calc, BOOL isSlow)
{
    NSError *error = nil;
    if (!Check([calc connectWithError: &error], @"connect", [error description]))
        return NO;
    Check([[calc path] isEqualToArray: @[@"HOME"]], @"path", [[calc path] description]);

    Check([calc makeDirectory:@"D1" error:&error] && [calc changeToPath:@[@"HOME", @"D1"] error:&error], @"new directory", [error description]);
    NSArray *items = [calc itemsWithError: &error];
    Check(items && 0 == [items count], @"empty directory", [error description]);
    Check([calc freeMemory] > 100000 && [calc freeMemory] < 131072, @"free memory", [NSString stringWithFormat: @"%f", [calc freeMemory]]);

    NSMutableData *bytes = [NSMutableData dataWithCapacity: 3000];
    int i;
    for (i = 0; i < 3000; ++i)
    {
        const BYTE byte = i * i >> 3;
        [bytes appendBytes:&byte length:1];
    }
    NSData *binary = HpFileFromData(bytes);
    Check([calc writeContents:binary name:@"BLOB" progress:nil error:&error], @"send a binary object", [error description]);
    Check([calc writeContents:binary name:@"BLOB" progress:nil error:&error], @"replace it", [error description]);
    Check([calc writeContents:[@"Hello, \u03C0 \u2260 3\nSecond line" dataUsingEncoding: NSUTF8StringEncoding] name:@"NOTE" progress:nil error:&error], @"send text", [error description]);
    Check([calc writeContents:Latin1(@"%%HP: T(3)A(D)F(.);\r\n\\<< 1 2 + \\>>") name:@"PROG" progress:nil error:&error], @"send a program as text", [error description]);

    items = [calc itemsWithError: &error];
    NSString *list = [[items valueForKey: @"name"] componentsJoinedByString: @" "];
    Check([list isEqualToString: @"PROG NOTE BLOB"], @"list", [list stringByAppendingFormat: @" %@", error]);
    if (3 == [items count])
    {
        Check([[[items valueForKey: @"kind"] componentsJoinedByString: @" "] isEqualToString: @"Program String String"], @"kinds", [[items valueForKey: @"kind"] description]);
        Check([(TransferItem *)items[2] size] > 3000 && [(TransferItem *)items[2] size] < 3020, @"size", [[items valueForKey: @"size"] description]);
        NSData *back = [calc contentsOfItem:items[2] progress:nil error:&error];
        Check([back length] >= 8 && [[back subdataWithRange: NSMakeRange(8, [back length] < 8 ? 0 : [back length] - 8)] isEqualToData: [binary subdataWithRange: NSMakeRange(8, [binary length] - 8)]],
              @"fetch the binary object", [NSString stringWithFormat: @"%lu bytes, %@", (unsigned long)[back length], error]);
        error = nil;
        Check(!isSlow || (nil == [calc contentsOfItem:items[2] progress:^BOOL(NSUInteger done) { return done < 500; } error:&error] && KermitErrorCancelled == [error code]), @"cancel", [error description]);
        Check([calc removeItem:items[1] error:&error] && 2 == [[calc itemsWithError: &error] count], @"delete", [error description]);
    }
    // Many variables, and a path that is longer than a line of the calculator's answers.
    NSMutableArray *deep = [NSMutableArray arrayWithObject: @"HOME"];
    for (i = 0; i < 4; ++i)
    {
        NSString *name = [NSString stringWithFormat: @"ADIRECTORYWITHALONGNAME%d", i];
        [calc changeToPath:deep error:NULL];
        [calc makeDirectory:name error:NULL];
        [deep addObject: name];
    }
    error = nil;
    Check([calc changeToPath:deep error:&error] && [[calc path] isEqualToArray: deep], @"long path", [NSString stringWithFormat: @"%@ %@", [calc path], error]);
    error = nil;
    items = [calc changeToPath:@[@"HOME", @"MANY"] error:&error] ? [calc itemsWithError: &error] : nil;
    Check(120 == [items count] && [[items[0] name] isEqualToString: @"V1120"], @"many variables", [NSString stringWithFormat: @"%lu %@", (unsigned long)[items count], error]);
    error = nil;
    Check(![calc changeToPath:@[@"HOME", @"NOPE"] error:&error] && CalculatorErrorNoDirectory == [error code], @"no such directory", [error description]);
    error = nil;
    Check(![calc writeContents:binary name:@"BIN" progress:nil error:&error] && (KermitErrorRefused == [error code] || CalculatorErrorRefused == [error code]), @"name of a command", [error description]);
    Check([[calc validNameForName: @"2nd-file v2.lib"] isEqualToString: @"F2ndfilev2"], @"valid name", [calc validNameForName: @"2nd-file v2.lib"]);
    Check([calc changeToPath:@[@"HOME"] error:&error] , @"back to HOME", [error description]);
    return YES;
}

// The calculator is the server, and the Mac is at the other end of its serial cable.
static void RunTransfer(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    PrepareCalculator(@"SERVER 33");
    NSError *error = nil;
    SerialLink *link = [[[SerialLink alloc] initWithDevice:[[NSUserDefaults standardUserDefaults] stringForKey: @"TransferPort"] baudRate:9600 error:&error] autorelease];
    CalculatorPlace *calc = [[[CalculatorPlace alloc] initWithConnection: [[[ServerConnection alloc] initWithLink: link] autorelease]] autorelease];
    if (!CheckCalculatorPlace(calc, YES))
        return;
    [calc disconnect];
    Check(WaitForStack(33, 22), @"stack of the user", StackDescription());
    CheckUserFlags();
}

static void RunEmulatedPlace(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    PrepareCalculator(@"-62 SF 33");
    CalculatorPlace *calc = [[[CalculatorPlace alloc] initWithConnection: [[[EmulatedConnection alloc] init] autorelease]] autorelease];
    if (!CheckCalculatorPlace(calc, NO))
        return;
    Check(WaitForStack(33, 22), @"stack of the user", StackDescription());
    __block BOOL userMode = NO;
    RunInEventLoop(^{ userMode = RPL_GetSystemFlag(62); RPL_SetSystemFlag(62, FALSE); });
    Check(userMode, @"user mode", @"it is off");
    CheckUserFlags();

    // A program goes on running, and finishes.
    Paste(@"\u00AB 1 8 START 1 WAIT NEXT 55 \u00BB");
    Tap(kKeyEval);
    [NSThread sleepForTimeInterval: 0.5];
    NSError *busy = nil;
    Check(![calc connectWithError: &busy] && CalculatorErrorBusy == [busy code], @"running program", [busy description]);
    Check(WaitForStack(55, NAN), @"end of the program", StackDescription());

    // Switched off, it is switched on.
    Tap(kKeyRightShift);
    Tap(kKeyOn);
    WaitForDisplay(NO);
    WaitUntilIdle();
    NSError *error = nil;
    NSArray *items = [calc itemsWithError: &error];
    Check([items count] > 0, @"calculator that was off", [error description]);
}

static NSString *Names(TransferPane *pane)
{
    return [[[pane items] valueForKey: @"name"] componentsJoinedByString: @" "];
}

// Runs an action of the window and waits until it has done everything, or for limit seconds.
static BOOL RunInWindow(TransferWindowController *controller, NSTimeInterval limit, dispatch_block_t action)
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: limit];
    __block BOOL busy = YES;
    RunInEventLoop(action);
    while (busy && [deadline timeIntervalSinceNow] > 0)
    {
        [NSThread sleepForTimeInterval: 0.05];
        RunInEventLoop(^{ busy = [controller isBusy]; });
    }
    return !busy;
}

// Like a click on a row.
static void Select(TransferWindowController *controller, TransferPane *pane, NSString *name)
{
    [[controller window] makeFirstResponder: [pane table]];
    Check([pane selectItemNamed: name] && [[[pane selectedItems] valueForKey: @"name"] isEqualToArray: @[name]],
          [@"select " stringByAppendingString: name], [[pane selectedItems] description]);
}

static void RunTransferWindow(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    Paste(@"\u00AB { 1 2 } 'LST' STO \"One\" 10 CHR + \"Two\" + 'NOTE' STO 'DIR1' CRDIR SERVER 33 \u00BB");
    Tap(kKeyEval);
    [NSThread sleepForTimeInterval: 1];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent: @"Files"];
    [files createDirectoryAtPath:[folder stringByAppendingPathComponent: @"Inner"] withIntermediateDirectories:YES attributes:nil error:NULL];
    [@"Remember \u03C0" writeToFile:[folder stringByAppendingPathComponent: @"my notes.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [[NSMutableData dataWithLength: 6000] writeToFile:[folder stringByAppendingPathComponent: @"ZEROS.bin"] atomically:YES];

    // The calculator has its end of the cable open already; the window gets the other one.
    __block TransferWindowController *window = nil;
    RunInWindow(nil, 0, ^{
        [defaults setVolatileDomain:@{@"SerialPort": [defaults stringForKey: @"TransferPort"], @"TransferFolder": folder} forName:NSArgumentDomain];
        window = [[TransferWindowController alloc] init];
        [window showWindow: nil];
    });
    TransferPane *mac = [window localPane], *calc = [window calculatorPane];
    Check(RunInWindow(window, 5, ^{}) && [Names(mac) isEqualToString: @"Inner my notes.txt ZEROS.bin"], @"folder of the Mac", Names(mac));
    CheckInvisible();
    Check(RunInWindow(window, 20, ^{ [window toggleConnection: nil]; }) && [Names(calc) hasSuffix: @"DIR1 NOTE LST"], @"connect", [Names(calc) stringByAppendingFormat: @" %@", gExpectedAlert]);

    // The proposed name is accepted.
    Check(RunInWindow(window, 30, ^{ Select(window, mac, @"my notes.txt"); [window copySelection: nil]; }) && [Names(calc) hasPrefix: @"mynotes "], @"copy to the calculator", [Names(calc) stringByAppendingFormat: @" %@", gExpectedAlert]);
    RunInWindow(window, 30, ^{ Select(window, calc, @"NOTE"); [window copySelection: nil]; });
    NSString *text = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent: @"NOTE.txt"] encoding:NSUTF8StringEncoding error:NULL];
    Check([text isEqualToString: @"One\nTwo"], @"copy a string to the Mac", [NSString stringWithFormat: @"%@ %@", text, gExpectedAlert]);
    RunInWindow(window, 30, ^{ Select(window, calc, @"LST"); [window copySelection: nil]; });
    Check([[NSData dataWithContentsOfFile: [folder stringByAppendingPathComponent: @"LST.hp"]] length] > 8, @"copy a list to the Mac", [Names(mac) stringByAppendingFormat: @" %@", gExpectedAlert]);

    // Stopped in the middle, the calculator must still be a server.
    RunInWindow(window, 0, ^{ Select(window, mac, @"ZEROS.bin"); [window copySelection: nil]; });
    [NSThread sleepForTimeInterval: 1.5];
    __block BOOL wasBusy = NO;
    RunInWindow(window, 30, ^{ wasBusy = [window isBusy]; [window cancel: nil]; });
    Check(wasBusy && ![Names(calc) containsString: @"ZEROS"], @"cancel a copy to the calculator", Names(calc));
    Check(RunInWindow(window, 20, ^{ [window pane:calc openPath:@[@"HOME", @"DIR1"]]; }) && 0 == [[calc items] count] && [calc items], @"open a directory", [Names(calc) stringByAppendingFormat: @" %@", gExpectedAlert]);
    RunInWindow(window, 20, ^{ [window pane:calc openPath:@[@"HOME"]]; });
    Check(RunInWindow(window, 20, ^{ Select(window, calc, @"LST"); [window deleteSelection: nil]; }) && [Names(calc) isEqualToString: @"mynotes IOPAR DIR1 NOTE"], @"delete", [Names(calc) stringByAppendingFormat: @" %@", gExpectedAlert]);

    Check(RunInWindow(window, 20, ^{ [window toggleConnection: nil]; }) && nil == [calc place], @"disconnect", Names(calc));
    Check(WaitForStack(33, NAN), @"end of the server", StackDescription());
}


// The other calculator of the next scenario.
static void RunServer(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    Paste(@"\u00AB { 5 6 } 'OTHER' STO SERVER GIFT 77 \u00BB");
    Tap(kKeyEval);
    BOOL done = NO;
    int i;
    for (i = 0; i < 8 && !done; ++i)
        done = WaitForStack(77, NAN);
    Check(done && WaitForStack(77, 42), @"the copy arrived in the other calculator", StackDescription());
}

// Copies between the emulated calculator and one at the cable, whose port the emulated one
// has open.
static void RunEmulatorToServer(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    RunProgram(@"\u00AB 42 'GIFT' STO OPENIO \u00BB");
    [NSThread sleepForTimeInterval: 1];
    __block TransferWindowController *window = nil;
    RunInWindow(nil, 0, ^{ window = [[TransferWindowController alloc] init]; });
    TransferPane *emulated = [window localPane], *calc = [window calculatorPane];
    RunInWindow(window, 5, ^{});
    Check(RunInWindow(window, 20, ^{ [window showEmulator: nil]; }) && [Names(emulated) containsString: @"GIFT"], @"the emulated calculator in the window", [Names(emulated) stringByAppendingFormat: @" %@", gExpectedAlert]);
    Check(RunInWindow(window, 30, ^{ [window toggleConnection: nil]; }) && [Names(calc) containsString: @"OTHER"], @"both calculators", [Names(calc) stringByAppendingFormat: @" %@", gExpectedAlert]);
    Select(window, emulated, @"GIFT");
    Check(RunInWindow(window, 30, ^{ [window copySelection: nil]; }) && [Names(calc) containsString: @"GIFT"], @"copy to the other calculator", [Names(calc) stringByAppendingFormat: @" %@", gExpectedAlert]);
    Select(window, calc, @"OTHER");
    Check(RunInWindow(window, 30, ^{ [window copySelection: nil]; }) && [Names(emulated) containsString: @"OTHER"], @"copy from the other calculator", [Names(emulated) stringByAppendingFormat: @" %@", gExpectedAlert]);
    RunInWindow(window, 20, ^{ [window toggleConnection: nil]; });
    NSString *list = RunProgram(@"\u00AB OTHER OBJ\u2192 DROP + \u00BB");
    Check([list isEqualToString: @"11"], @"the copy in the emulated calculator", list);
    RunInWindow(window, 5, ^{ [window showFolder: nil]; });
    Check([[emulated items] count] > 0 && ![Names(emulated) containsString: @"GIFT"], @"back to the folder", Names(emulated));
}

// What arrives at the other end of the cable within a second.
static NSString *Arrived(SerialLink *link)
{
    NSMutableString *text = [NSMutableString string];
    int byte;
    while (-1 != (byte = [link readByteWithTimeout: 1]))
        [text appendFormat: @"%c", byte];
    return text;
}

static void RunLendPort(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *port = [defaults stringForKey: @"SerialPort"];
    SerialLink *farEnd = [[[SerialLink alloc] initWithDevice:[defaults stringForKey: @"TransferPort"] baudRate:9600 error:NULL] autorelease];
    RunProgram(@"\u00AB \"one\" XMIT \u00BB");
    NSString *text = Arrived(farEnd);
    Check([text isEqualToString: @"one"], @"the calculator has the port", text);

    BorrowSerialDevice(port);
    NSError *error = nil;
    SerialLink *link = [[SerialLink alloc] initWithDevice:port baudRate:9600 error:&error];
    Check(nil != link && [link write: Latin1(@"mac")], @"the Mac gets the port", [error description]);
    NSString *sent = RunProgram(@"\u00AB DROP \"two\" XMIT \u00BB");
    Check([sent isEqualToString: @"1"], @"the calculator goes on without it", sent);
    text = Arrived(farEnd);
    Check([text isEqualToString: @"mac"], @"only the Mac uses it", text);
    [link release];
    ReturnSerialDevice();
    [NSThread sleepForTimeInterval: 1.5];
    RunProgram(@"\u00AB DROP \"three\" XMIT \u00BB");
    text = Arrived(farEnd);
    Check([text isEqualToString: @"three"], @"the calculator gets it back", text);

    // Nobody answers at the other end, but the window must get as far as asking.
    __block TransferWindowController *window = nil;
    RunInWindow(nil, 0, ^{ window = [[TransferWindowController alloc] init]; });
    RunInWindow(window, 5, ^{});
    Check(RunInWindow(window, 40, ^{ [window toggleConnection: nil]; }) && [gExpectedAlert containsString: @"does not answer"], @"the window takes the port", gExpectedAlert);
    [farEnd discardInput];
    [NSThread sleepForTimeInterval: 1.5];
    RunProgram(@"\u00AB DROP \"four\" XMIT \u00BB");
    text = Arrived(farEnd);
    Check([text hasSuffix: @"four"], @"and returns it", text);
    CheckInput(@"after lending the port:");
}


#pragma mark - Printer

// Prints to a file; returns a picture of the first page, or nil.
static NSBitmapImageRep *PrintedPage(NSPrintOperation *operation)
{
    NSURL *file = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]]];
    [[[operation printInfo] dictionary] setObject:file forKey:NSPrintJobSavingURL];
    [[operation printInfo] setJobDisposition: NSPrintSaveJob];
    [operation setShowsPrintPanel: NO];
    [operation setShowsProgressPanel: NO];
    [operation runOperation];
    NSImage *page = [[[NSImage alloc] initWithContentsOfURL: file] autorelease];
    [[NSFileManager defaultManager] removeItemAtURL:file error:NULL];
    return page ? [NSBitmapImageRep imageRepWithData: [page TIFFRepresentation]] : nil;
}

static NSUInteger CountInk(NSBitmapImageRep *page)
{
    NSInteger x, y;
    NSUInteger ink = 0;
    for (y = 0; y < [page pixelsHigh]; ++y)
        for (x = 0; x < [page pixelsWide]; ++x)
        {
            NSColor *color = [[page colorAtX:x y:y] colorUsingColorSpace: [NSColorSpace deviceRGBColorSpace]];
            ink += [color alphaComponent] > 0.5 && [color brightnessComponent] < 0.5;
        }
    return ink;
}

static void RunPrint(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CalcPrinter *printer = [CalcPrinter sharedPrinter];
    RunProgram(@"\u00AB 0 DELAY \"48GX \u00E4\u00DF \u2192\u03C0\u221A\" PR1 DROP 123.5 PR1 CR PRLCD \u00BB");
    Check(WaitUntil(^BOOL{ return [[[printer paper] lastObject] isKindOfClass: [PrintedGraphics class]] && [(PrintedGraphics *)[[printer paper] lastObject] height] >= 64; }),
          @"print", [[printer paper] description]);
    NSArray *paper = [printer paper];
    Check([paper count] == 4 && [[paper subarrayWithRange: NSMakeRange(0, 3)] isEqualToArray: @[@"48GX \u00E4\u00DF \u2192\u03C0\u221A", @"123.5", @""]], @"printed text", [paper description]);

    PrintedGraphics *screen = [paper lastObject];
    NSUInteger x, y, black = 0;
    if (![screen isKindOfClass: [PrintedGraphics class]])
        return;
    for (y = 0; y < [screen height]; ++y)
        for (x = 0; x < [screen width]; ++x)
            black += [screen isBlackAtX:x y:y];
    Check(131 == [screen width] && 64 == [screen height] && black > 300 && black < 4000, @"printed display",
          [NSString stringWithFormat: @"%lu x %lu, %lu black dots", (unsigned long)[screen width], (unsigned long)[screen height], (unsigned long)black]);

    __block BOOL shown = NO;
    __block NSUInteger pictures = 0;
    RunInEventLoop(^{
        for (NSWindow *window in [NSApp windows])
            shown |= [window isVisible] && [[window windowController] isKindOfClass: [PrinterWindowController class]];
        NSAttributedString *text = [[[[PrinterWindowController alloc] init] autorelease] printedText];
        [text enumerateAttribute:NSAttachmentAttributeName inRange:NSMakeRange(0, [text length]) options:0 usingBlock:^(id value, NSRange range, BOOL *stop) { pictures += nil != value; }];
    });
    Check(shown && 1 == pictures, @"printer window", [NSString stringWithFormat: @"shown %d, %lu pictures", shown, (unsigned long)pictures]);
    CheckInvisible();
    __block NSUInteger paperInk = 0, calculatorInk = 0;
    RunInEventLoop(^{
        paperInk = CountInk(PrintedPage([[[[PrinterWindowController alloc] init] autorelease] printOperation]));
        CalcDocument *document = [[[NSDocumentController sharedDocumentController] documents] firstObject];
        calculatorInk = CountInk(PrintedPage([document printOperationWithSettings:@{} error:NULL]));
    });
    Check(paperInk > 500 && paperInk < 20000, @"print the paper on the Mac", [NSString stringWithFormat: @"%lu dark pixels", (unsigned long)paperInk]);
    Check(calculatorInk > 20000, @"print a picture of the calculator", [NSString stringWithFormat: @"%lu dark pixels", (unsigned long)calculatorInk]);
    CheckInput(@"after printing:");
}


#pragma mark - Memory card

extern LPBYTE pbyPort2;
extern DWORD  dwPort2Size;

static NSString *CardPath(void)
{
    return [NSHomeDirectory() stringByAppendingPathComponent: @"My cärd 1.bin"];
}

static BOOL WaitForCard(DWORD size)
{
    return WaitUntil(^BOOL{ return size == (pbyPort2 ? dwPort2Size : 0); });
}

static void RunCard(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    Paste(@"\u00AB 7 'B' STO \u00BB");
    Tap(kKeyEval);
    WaitUntilIdle();
    __block BOOL created = NO;
    RunInEventLoop(^{
        CalcPrefController *settings = [[[CalcPrefController alloc] init] autorelease];
        created = NewPort2(CardPath(), 128) && IsPort2File(CardPath()) && !IsPort2File([[NSBundle mainBundle] executablePath]);
        [settings setPort2Writeable: YES];
        [settings setPort2Filename: CardPath()];
        created = created && [[[settings Port2Filename] precomposedStringWithCanonicalMapping] isEqualToString: [CardPath() precomposedStringWithCanonicalMapping]];
    });
    Check(created, @"create a card", @"the file or the setting is wrong");
    if (!Check(WaitForCard(128), @"attach the card", [NSString stringWithFormat: @"%u KB", dwPort2Size]))
        return;
    // A key press makes the calculator notice the card and restart.
    WaitUntilIdle();
    Tap(kKeyOn);
    WaitUntilIdle();
    Paste(@"\u00AB PINIT 42 :2:A STO B :2:A RCL \u00BB");
    Tap(kKeyEval);
    Check(WaitForStack(42, 7), @"store on the card, variables are kept", StackDescription());
    QuitApp();
}

// The runner's cards hold the nibbles i * 7 + i / 256 (port 1) and one more (port 2).
static BOOL IsTestCard(MemoryCard *card, NSUInteger kilobytes, UINT offset)
{
    const BYTE *nibbles = [[card nibbles] bytes];
    NSUInteger i;
    if ([card kilobytes] != kilobytes)
        return NO;
    for (i = 0; i < [[card nibbles] length]; ++i)
        if (nibbles[i] != ((i * 7 + i / 256 + offset) & 0xF))
            return NO;
    return YES;
}

static void RunCardImport(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent: @"cards"];
    NSArray *cards = [CardImporter cardsInFile: [folder stringByAppendingPathComponent: @"old.m48"]];
    NSArray *packed = [CardImporter cardsInFile: [folder stringByAppendingPathComponent: @"packed.bin"]];
    NSArray *broken = [CardImporter cardsInFile: [folder stringByAppendingPathComponent: @"short.m48"]];
    Check(2 == [cards count] && IsTestCard(cards[0], 128, 0) && IsTestCard(cards[1], 256, 1), @"cards of an m48 document", [cards description]);
    Check(1 == [packed count] && IsTestCard(packed[0], 32, 0), @"packed card image", [packed description]);
    Check(0 == [broken count], @"damaged document has no cards", [broken description]);
    if (gFailures)
        return;
    __block BOOL same = NO;
    RunInEventLoop(^{
        NSString *first = [CardImporter saveCard:cards[1] fromFile:@"/x/old.m48" error:NULL];
        NSString *second = [CardImporter saveCard:cards[1] fromFile:@"/x/old.m48" error:NULL];
        CalcPrefController *settings = [[[CalcPrefController alloc] init] autorelease];
        [settings setPort2Filename: second];
        same = first && second && ![first isEqualToString: second] && IsPort2File(first) && pbyPort2 && 256 == dwPort2Size
            && 0 == memcmp(pbyPort2, [[cards[1] nibbles] bytes], [[cards[1] nibbles] length]);
        [settings setPort2Filename: nil];
    });
    Check(same, @"attach an imported card", @"it has other contents");
}

static void RunCardAgain(void)
{
    if (!CheckOpened())
        return;
    Check(WaitForCard(128), @"card after a restart", @"it is not attached");
    Check(WaitForStack(42, 7), @"stack after a restart with a card", StackDescription());
    Paste(@"\u00AB :2:A RCL 1 + \u00BB");
    Tap(kKeyEval);
    Check(WaitForStack(43, 42), @"read from the card", StackDescription());
    RunInEventLoop(^{ [[[[CalcPrefController alloc] init] autorelease] setPort2Filename: nil]; });
    Check(WaitForCard(0), @"remove the card", @"it is still attached");
    WaitUntilIdle();
    Tap(kKeyOn);
    WaitUntilIdle();
    CheckInput(@"after removing the card:");
}


#pragma mark - Skins, ROMs and other files

static void RunBadSkin(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"before a failed skin change:");
    BOOL returned = RunInEventLoop(^{
        NSString *folder = [[Backend() selfTestKmlPath] stringByDeletingLastPathComponent];
        NSMenuItem *item = [[[NSMenuItem alloc] init] autorelease];
        [item setRepresentedObject: [folder stringByAppendingPathComponent: @"missing.kml"]];
        [Backend() changeKml: item];
    });
    Check(returned, @"failed skin change", @"main thread hangs");
    Check(1 == gAlerts && [gExpectedAlert containsString: @"MISSING.ROM"], @"alert about the failed skin change", gExpectedAlert ?: @"none");
    Check(WaitForStack(321654987, [kDigits doubleValue]), @"failed skin change keeps stack", StackDescription());
    Tap(KeyForDigit('5'));
    Tap(kKeyEnter);
    Check(WaitForStack(5, 321654987), @"input after a failed skin change", StackDescription());
}

// The skin cannot be opened and the alert about it contains all texts.
static void CheckRefusedRom(NSArray *texts)
{
    BOOL shown = WaitUntil(^BOOL{ return nil != gExpectedAlert; });
    if (!Check(shown, @"alert about the ROM", @"none was shown"))
        return;
    for (NSString *text in texts)
        Check([gExpectedAlert containsString: text], [@"alert says " stringByAppendingString: text], gExpectedAlert);
    Check(1 == gAlerts, @"one alert", [NSString stringWithFormat: @"%d alerts", gAlerts]);
    Check(![Backend() isRunning], @"no calculator without a ROM", @"one is running");
}

static void RunImport(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"before the import:");
    NSString *source = [NSHomeDirectory() stringByAppendingPathComponent: @"import"];
    NSString *target = [CalcPrefController userCalculatorsPath];
    __block SkinImport *folder, *again, *archive;
    RunInEventLoop(^{
        folder = [[SkinImporter importFrom:source replacing:NO] retain];
        again = [[SkinImporter importFrom:source replacing:NO] retain];
        archive = [[SkinImporter importFrom:[source stringByAppendingPathExtension: @"zip"] replacing:NO] retain];
    });
    NSString *problems = [[[folder problems] sortedArrayUsingSelector: @selector(compare:)] componentsJoinedByString: @" / "];
    NSArray *files = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:[target stringByAppendingPathComponent: @"Good One"] error:NULL] sortedArrayUsingSelector: @selector(compare:)];
    Check(1 == [[folder installed] count], @"import from a folder", [[folder installed] description]);
    Check([files isEqualToArray: @[@"Good One.kml", @"Picture.bmp"]], @"only needed files are copied", [files description]);
    Check(4 == [[folder problems] count] && [problems containsString: @"HP 48SX"] && [problems containsString: @"nopicture.bmp"] && [problems containsString: @"outside"], @"unusable skins are explained", problems);
    Check([[again existing] isEqualToArray: @[@"Good One"]] && 0 == [[again installed] count], @"existing skins are kept", [[again existing] description]);
    Check(1 == [[archive installed] count] && [[[archive installed][0] lastPathComponent] isEqualToString: @"Zipped.kml"], @"import from a zip archive", [[archive problems] description]);
    if ([[folder installed] count])
        CheckSkinChange([folder installed][0]);
    QuitApp();
}

static void RunImported(void)
{
    if (!CheckOpened())
        return;
    __block NSString *skin = nil;
    RunInEventLoop(^{ skin = [[Backend() selfTestKmlName] copy]; });
    Check([skin isEqualToString: @"Good One.kml"], @"imported skin after a restart", skin);
    Check(WaitForStack(321654987, [kDigits doubleValue]), @"stack with the imported skin", StackDescription());
}

static void RunForeign(BOOL withCard)
{
    if (!CheckOpened())
        return;
    __block NSURL *file = nil;
    RunInEventLoop(^{ file = [[[[NSDocumentController sharedDocumentController] documents] firstObject] fileURL]; });
    Check(WaitForStack(321654987, [kDigits doubleValue]), @"stack from another emulator", StackDescription());
    Check(nil == file, @"opens as a new calculator", [file path]);
    Check((withCard ? 1 : 0) == gAlerts, @"question about the card", [NSString stringWithFormat: @"%d alerts", gAlerts]);
    Check(WaitForCard(withCard ? 128 : 0), @"card from another emulator", [NSString stringWithFormat: @"%u KB", dwPort2Size]);
    CheckClock();
    QuitApp();
}

static void RunNoRom(void)
{
    CheckRefusedRom(@[@"MISSING.ROM", [CalcPrefController userCalculatorsPath]]);
}

static NSString *UserRomPath(void)
{
    return [[CalcPrefController userCalculatorsPath] stringByAppendingPathComponent: @"ROM.48G"];
}

static void RunFirstStart(void)
{
    CheckRefusedRom(@[@"ROM.48G", [CalcPrefController userCalculatorsPath]]);
    NSString *rom = [[[NSProcessInfo processInfo] environment] objectForKey: @"EMU48_SELFTEST_ROM"];
    if (!Check([[NSFileManager defaultManager] copyItemAtPath:rom toPath:UserRomPath() error:NULL], @"add the ROM", @"cannot copy it"))
        return;
    ClickDockIcon();
    if (CheckOpened())
        QuitApp();
}

static void RunBadRom(void)
{
    CheckRefusedRom(@[@"does not contain a calculator ROM"]);
}

static void RunBlank(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    QuitApp();
}


#pragma mark - Startup

@interface SelfTest : NSObject
@end

@implementation SelfTest
+ (void)load
{
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(launching:) name:NSApplicationWillFinishLaunchingNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(launched:) name:NSApplicationDidFinishLaunchingNotification object:nil];
}

+ (NSString *)scenario
{
    return [[[NSProcessInfo processInfo] environment] objectForKey: @"EMU48_SELFTEST_SCENARIO"];
}

// Unexpected alerts become failed checks: nobody is there to answer them.
+ (void)interceptAlerts
{
    BOOL expected = [@[@"norom", @"firststart", @"badrom", @"badskin", @"foreigncard", @"transferwindow", @"lendport", @"emulatortoserver"] containsObject: [self scenario]];
    Method show = class_getInstanceMethod([NSAlert class], @selector(runModal));
    method_setImplementation(show, imp_implementationWithBlock(^NSModalResponse(NSAlert *alert) {
        NSString *text = [NSString stringWithFormat: @"%@ %@", [alert messageText], [alert informativeText]];
        ++gAlerts;
        if (expected)
            gExpectedAlert = [text copy];
        else
            Check(NO, @"no alert", text);
        return NSAlertFirstButtonReturn;
    }));
}

// Records sound instead of playing it, creates all windows invisible and never
// takes the focus. The test build is also marked LSBackgroundOnly.
+ (void)stayInBackground
{
    method_setImplementation(class_getClassMethod([CalcBackend class], @selector(soundOutput)),
                             imp_implementationWithBlock(^id(Class backend) { return [SoundRecorder shared]; }));

    typedef id (*Initializer)(id, SEL, NSRect, NSWindowStyleMask, NSBackingStoreType, BOOL);
    SEL selector = @selector(initWithContentRect:styleMask:backing:defer:);
    Method method = class_getInstanceMethod([NSWindow class], selector);
    Initializer original = (Initializer)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^id(NSWindow *window, NSRect rect, NSWindowStyleMask style, NSBackingStoreType backing, BOOL defer) {
        window = original(window, selector, rect, style, backing, defer);
        [window setAlphaValue: 0];
        [window setIgnoresMouseEvents: YES];
        return window;
    }));
    // The emulation draws into the view, so it must have ended before.
    Method dealloc = class_getInstanceMethod([CalcView class], @selector(dealloc));
    void (*originalDealloc)(id, SEL) = (void (*)(id, SEL))method_getImplementation(dealloc);
    method_setImplementation(dealloc, imp_implementationWithBlock(^(CalcView *view) {
        if ([[CalcBackend sharedBackend] isRunning] && view == [[CalcBackend sharedBackend] calcView])
            Check(NO, @"emulation ends before its view", @"it still runs");
        originalDealloc(view, @selector(dealloc));
    }));
    for (Class windowClass in @[[NSWindow class], [NSPanel class]])
        class_replaceMethod(windowClass, @selector(canBecomeKeyWindow), imp_implementationWithBlock(^BOOL(NSWindow *window) { return NO; }), "B@:");

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
        Check(NO, @"stays in the background", @"the test app became active");
    }];
}

+ (void)launching:(NSNotification *)notification
{
    [self stayInBackground];
    if ([[self scenario] isEqualToString: @"firststart"])
        [[NSFileManager defaultManager] removeItemAtPath:UserRomPath() error:NULL];
    if ([[[NSProcessInfo processInfo] environment] objectForKey: @"EMU48_SELFTEST_FORGET"])
    {
        Method note = class_getInstanceMethod([CalcDocumentController class], @selector(noteNewRecentDocument:));
        method_setImplementation(note, imp_implementationWithBlock(^(NSDocumentController *controller, NSDocument *document) {}));
    }
    [self interceptAlerts];
}

+ (void)launched:(NSNotification *)notification
{
    gPendingBlocks = [[NSMutableArray alloc] init];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskApplicationDefined handler:^NSEvent *(NSEvent *event) {
        dispatch_block_t block = nil;
        @synchronized (gPendingBlocks)
        {
            if ([gPendingBlocks count])
            {
                block = [[gPendingBlocks objectAtIndex: 0] retain];
                [gPendingBlocks removeObjectAtIndex: 0];
            }
        }
        if (block)
            block();
        [block release];
        return event;
    }];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:self withObject:nil];
}

+ (void)run
{
    @autoreleasepool
    {
        NSString *scenario = [self scenario];
        if ([scenario isEqualToString: @"session"])
            RunSession();
        else if ([scenario isEqualToString: @"typing"])
            RunTyping();
        else if ([scenario isEqualToString: @"close"])
            RunClose();
        else if ([scenario isEqualToString: @"restore"])
            RunRestore();
        else if ([scenario isEqualToString: @"save"])
            RunSave();
        else if ([scenario isEqualToString: @"resume"])
            RunResume();
        else if ([scenario isEqualToString: @"resumed"])
            RunResumed();
        else if ([scenario isEqualToString: @"second"])
            RunSecond();
        else if ([scenario isEqualToString: @"closebutton"])
            RunCloseButton();
        else if ([scenario isEqualToString: @"blank"])
            RunBlank();
        else if ([scenario isEqualToString: @"autosave"])
            RunAutoSave();
        else if ([scenario isEqualToString: @"unsaved"])
            RunUnsaved();
        else if ([scenario isEqualToString: @"held"])
            RunHeld();
        else if ([scenario isEqualToString: @"released"])
            RunReleased();
        else if ([scenario isEqualToString: @"cpu"])
            RunCpu();
        else if ([scenario isEqualToString: @"onkey"])
            RunOnKey();
        else if ([scenario isEqualToString: @"clipboard"])
            RunClipboard();
        else if ([scenario isEqualToString: @"sound"])
            RunSound();
        else if ([scenario isEqualToString: @"battery"])
            RunBattery();
        else if ([scenario isEqualToString: @"print"])
            RunPrint();
        else if ([scenario isEqualToString: @"serial"])
            RunSerial();
        else if ([scenario isEqualToString: @"unplugged"])
            RunUnplugged();
        else if ([scenario isEqualToString: @"replugged"])
            RunReplugged();
        else if ([scenario isEqualToString: @"kermitsend"])
            RunKermitSend();
        else if ([scenario isEqualToString: @"kermitreceive"])
            RunKermitReceive();
        else if ([scenario isEqualToString: @"transfer"])
            RunTransfer();
        else if ([scenario isEqualToString: @"transferwindow"])
            RunTransferWindow();
        else if ([scenario isEqualToString: @"lendport"])
            RunLendPort();
        else if ([scenario isEqualToString: @"emulatedplace"])
            RunEmulatedPlace();
        else if ([scenario isEqualToString: @"server"])
            RunServer();
        else if ([scenario isEqualToString: @"emulatortoserver"])
            RunEmulatorToServer();
        else if ([scenario isEqualToString: @"card"])
            RunCard();
        else if ([scenario isEqualToString: @"cardimport"])
            RunCardImport();
        else if ([scenario isEqualToString: @"cardagain"])
            RunCardAgain();
        else if ([scenario isEqualToString: @"foreign"])
            RunForeign(NO);
        else if ([scenario isEqualToString: @"foreigncard"])
            RunForeign(YES);
        else if ([scenario isEqualToString: @"badskin"])
            RunBadSkin();
        else if ([scenario isEqualToString: @"import"])
            RunImport();
        else if ([scenario isEqualToString: @"imported"])
            RunImported();
        else if ([scenario isEqualToString: @"norom"])
            RunNoRom();
        else if ([scenario isEqualToString: @"firststart"])
            RunFirstStart();
        else if ([scenario isEqualToString: @"badrom"])
            RunBadRom();
        else
            Check(NO, @"scenario", @"EMU48_SELFTEST_SCENARIO is not set to a known scenario");
        Finish();
    }
}
@end

#endif
