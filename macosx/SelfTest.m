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
//    second   try to open another calculator, then quit
//    closebutton  close with the window's button, which saves; then click the
//                 Dock icon and expect the stack left by "resume"
//    autosave  input while saving periodically, then end without quitting
//    unsaved   expects no periodic saving
//    held      input, then end during a periodic save with a key held down
//    released  expects the stack and the pending digit left by "held"
//    badskin   change to "missing.kml" next to the open skin, which must fail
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
#import "CalcAppController.h"
#import "CalcBackend.h"
#import "CalcDebugger.h"
#import "CalcDocument.h"
#import "CalcPrefController.h"
#import "CalcPrefPanelController.h"
#import "CalcView.h"
#import "files.h"
#import <objc/runtime.h>

#define DOREAL              0x02933     // RPL prolog of a real number
#define TAP_HOLD            0.015       // shorter than a human click
#define TAP_GAP             0.060
#define TIMEOUT             8.0

static NSString * const kDigits = @"789456123";

// Position in the HP 48 keyboard matrix, as in a KML "OutIn" line.
typedef struct { unsigned out, in; } MatrixKey;

static const MatrixKey kKeyEnter = {4, 16};
static const MatrixKey kKeyF     = {8, 1};      // menu key below "NO"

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
static volatile int gTones = 0;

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

- (NSString *)selfTestKmlName
{
    return [[[state kml] kmlPath] lastPathComponent];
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

static void DeclineMemoryRecovery(void)
{
    Tap(kKeyF);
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
    Check(gTones > 0, @"beep after clearing the memory", @"the calculator played no tone");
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

static void RunClose(void)
{
    if (CheckOpened())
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

// The engine runs one calculator, so nothing may open another one next to it.
static void RunSecond(void)
{
    __block BOOL answered = NO;
    __block BOOL refused = NO;
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();

    // AppKit may ask for this late, after restoring window state.
    RunInEventLoop(^{ [(CalcAppController *)[NSApp delegate] applicationOpenUntitledFile: NSApp]; });
    CheckSingleCalculator(@"late request for a calculator");

    // As when double-clicking a file in the Finder.
    RunInEventLoop(^{
        NSString *skin = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent: @"Calculators/real48gx.kml"];
        [[NSDocumentController sharedDocumentController] openDocumentWithContentsOfURL:[NSURL fileURLWithPath: skin] display:YES completionHandler:^(NSDocument *document, BOOL wasOpen, NSError *error) {
            refused = nil == document && nil != error;
            answered = YES;
        }];
    });
    WaitUntil(^BOOL{ return answered; });
    Check(refused, @"second calculator is refused", @"it was opened");
    CheckSingleCalculator(@"still one calculator");
    CheckInput(@"after refusal:");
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

static NSUInteger CountSavedCalculators(void)
{
    NSString *folder = [[[CalcDocument defaultFileURL] path] stringByDeletingLastPathComponent];
    return [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL] count];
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

static void RunBadSkin(void)
{
    if (!CheckOpened())
        return;
    DeclineMemoryRecovery();
    CheckInput(@"before a failed skin change:");
    BOOL returned = RunInEventLoop(^{
        CalcDocument *document = [[[NSDocumentController sharedDocumentController] documents] firstObject];
        NSString *folder = [[[document fileURL] path] stringByDeletingLastPathComponent];
        NSMenuItem *item = [[[NSMenuItem alloc] init] autorelease];
        [item setRepresentedObject: [folder stringByAppendingPathComponent: @"missing.kml"]];
        [Backend() changeKml: item];
    });
    Check(returned, @"failed skin change", @"main thread hangs");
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

static void RunNoRom(void)
{
    CheckRefusedRom(@[@"MISSING.48G", [CalcPrefController userCalculatorsPath]]);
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
    BOOL expected = [@[@"norom", @"firststart", @"badrom"] containsObject: [self scenario]];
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

// Counts tones instead of playing them, creates all windows invisible and never
// takes the focus. The test build is also marked LSBackgroundOnly.
+ (void)stayInBackground
{
    method_setImplementation(class_getInstanceMethod([CalcBackend class], @selector(playToneWithFrequency:duration:)),
                             imp_implementationWithBlock(^(CalcBackend *backend, DWORD frequency, DWORD duration) { ++gTones; }));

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
        else if ([scenario isEqualToString: @"badskin"])
            RunBadSkin();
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
