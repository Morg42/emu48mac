//
//  CalcDocument.m
//  emu48mac
//
//  Created by Da Woon Jung on Wed Feb 18 2004.
//  Copyright (c) 2004 dwj. All rights reserved.
//  Modified in 2026, see README.md.
//

#import "CalcDocument.h"
#import "CalcAppController.h"
#import "CalcPrefController.h"
#import "CardImporter.h"
#import "CalcBackend.h"
#import "CalcView.h"
#import "rawlcd.h"
#import "engine.h"
#import "EMU48.H"
#import <objc/message.h>

static NSString * const kLastCalculator = @"LastCalculator";
static NSString * const kOtherCalculators = @"OtherCalculators";
#define MAX_OTHER_CALCULATORS 10

@interface CalcDocument ()
+ (NSString *)stateFileType;
+ (NSURL *)stateFolderURL;
@end

@implementation CalcDocument {
    BOOL isStopped;
    bool mustClose;
    NSTimer *autoSaveTimer;
}

- (IBAction)backupCalc:(id)sender
{
    [[CalcBackend sharedBackend] backup];
}

- (IBAction)changeKmlDummy:(id)sender
{
}

- (void)openObjectCore
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setResolvesAliases: YES];
    [panel setAllowsMultipleSelection: NO];
    NSInteger result = [panel runModal];
    if (result == NSModalResponseOK)
    {
        NSError *err = nil;
        if (![[CalcBackend sharedBackend] readFromObjectURL:[panel URL] error:&err] && err)
            [self presentError: err];
    }
}

- (IBAction)openObject:(id)sender
{
    if([[NSUserDefaults standardUserDefaults] boolForKey:@"LoadObjectWarning"]) {
        NSAlert *alert = [[NSAlert alloc] init];
        [alert setInformativeText:@"Warning: Trying to load an object while the emulator is busy will certainly result in a memory lost. Before loading an object you should be sure that the calculator is not doing anything.\n"
         @"Do you want to see this warning next time you try to load an object ?"];
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"No"];
        [alert addButtonWithTitle:@"Yes"];
        [alert setAlertStyle:NSAlertStyleWarning];
        NSModalResponse returnCode = [alert runModal];
        if (returnCode == NSAlertFirstButtonReturn)
            return;
        else if(returnCode == NSAlertSecondButtonReturn)
            [[NSUserDefaults standardUserDefaults] setBool:false forKey:@"LoadObjectWarning"];
    }
    [self openObjectCore];
}

- (IBAction)restoreCalc:(id)sender
{
    [[CalcBackend sharedBackend] restore];
}

- (IBAction)saveObject:(id)sender
{
    int result;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setAllowedFileTypes: @[@"com.dw.emu48-stack"]];
    [panel setCanSelectHiddenExtension: YES];
    result = (int)[panel runModal];
    if (result == NSModalResponseOK)
    {
        NSError *err = nil;
        if (![[CalcBackend sharedBackend] saveObjectAsURL:[panel URL] error:&err] && err)
            [self presentError: err];
    }
}

- (IBAction)resetCalc:(id)sender
{
    if (nState != SM_RUN)
        return;
    NSAlert *alert = [[NSAlert alloc] init];
    [alert setInformativeText:@"Are you sure you want to press the Reset Button ?"];
    [alert addButtonWithTitle:@"No"];
    [alert addButtonWithTitle:@"Yes"];
    [alert setAlertStyle:NSAlertStyleWarning];
    if ([alert runModal] == NSAlertSecondButtonReturn)
    {
        SwitchToState(SM_SLEEP);
        CpuReset();                            // register setting after Cpu Reset
        SwitchToState(SM_RUN);
    }
}

- (id)init
{
    self = [super init];
    if (self)
    {
        [self setHasUndoManager: NO];
    }
    return self;
}

- (void)dealloc
{
    [self stopCalculator];
    [super dealloc];
}

// Ends the emulation once. Later the engine may belong to another calculator.
- (void)stopCalculator
{
    [self stopAutoSave];
    if (!isStopped)
        [[CalcBackend sharedBackend] stop];
    isStopped = YES;
}

// The emulation draws into the window, so it ends first.
- (void)close
{
    [self stopCalculator];
    [super close];
}


// Prints a picture of the calculator.
- (NSPrintOperation *)printOperationWithSettings:(NSDictionary *)printSettings error:(NSError **)outError
{
    const NSRect bounds = [calcView bounds];
    NSBitmapImageRep *picture = [calcView bitmapImageRepForCachingDisplayInRect: bounds];
    [calcView cacheDisplayInRect:bounds toBitmapImageRep:picture];
    NSImage *image = [[[NSImage alloc] initWithSize: bounds.size] autorelease];
    [image addRepresentation: picture];
    NSImageView *page = [[[NSImageView alloc] initWithFrame: bounds] autorelease];
    [page setImage: image];

    NSPrintInfo *info = [[[self printInfo] copy] autorelease];
    [[info dictionary] addEntriesFromDictionary: printSettings];
    [info setHorizontalPagination: NSPrintingPaginationModeFit];
    [info setVerticalPagination: NSPrintingPaginationModeFit];
    return [NSPrintOperation printOperationWithView:page printInfo:info];
}

- (void)makeWindowControllers
{
    // Without a file it is saved as a new calculator.
    if ([[CalcBackend sharedBackend] isForeign])
        [self setFileURL: nil];
    [super makeWindowControllers];
}

- (NSString *)windowNibName
{
    return @"CalcWindow";
}

- (void)windowControllerDidLoadNib:(NSWindowController *)controller
{
    [super windowControllerDidLoadNib: controller];
    // The app reopens the last-used calculator itself (see
    // applicationOpenUntitledFile: / ReloadFiles); without this, macOS's
    // own window state restoration also fires and adds a second, blank
    // window it has no way to reconstruct the KML skin for.
    [[controller window] setRestorable: NO];
    CalcBackend *backend = [CalcBackend sharedBackend];
    [backend setCalcView: calcView];
    [backend finishInitWithViewContainer:[controller window]
                                lcdClass:[CalcRawLCD class]];
    //[backend performSelector:@selector(run) withObject:nil afterDelay:10.0];
    [backend run];
    [self updateChangeCount: NSChangeDone];
    [self startAutoSave];
    
    NSWindow * window = [calcView window];
    if(window) {
        if([[NSUserDefaults standardUserDefaults] boolForKey:@"AlwaysOnTop"])
            [window setLevel:NSFloatingWindowLevel];
        else
            [window setLevel:NSNormalWindowLevel];
    
        if(Chipset.nPosX == 0 && Chipset.nPosY == 0) {
            [window center];
        } else {
            NSPoint pos;
            pos.x = Chipset.nPosX;
            pos.y = Chipset.nPosY;
            [window setFrameOrigin:pos];
        }
    }
}

- (BOOL)readFromURL:(NSURL *)absoluteURL ofType:(NSString *)aType error:(NSError **)outError
{
    // Needed for the revert!!! SwitchToState(SM_INVALID);
    BOOL result = NO;
    if ([aType hasPrefix: @"com.dw.emu48-state"])
    {
        [[NSFileManager defaultManager] changeCurrentDirectoryPath: [[NSBundle mainBundle] bundlePath]];
        result = [[CalcBackend sharedBackend] readFromState:[absoluteURL path] error:outError];
        if (result)
        {
            CalcAppController * appDelegate = [NSApp delegate];
            [appDelegate populateChangeKmlMenu];
        }
        else
        {
//            if (outError)
//                *outError = [NSError errorWithDomain:[[NSBundle mainBundle] bundleIdentifier] code:-1 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:NSLocalizedString(@"State file could not be read because the associated calculator template file contains errors.",@""), NSLocalizedDescriptionKey, NSLocalizedString(@"The chosen calculator template file contains errors.",@""), NSLocalizedFailureReasonErrorKey, nil]];
        }
        return result;
    }
    else if ([aType isEqualToString: @"com.dw.emu48-kml"])
    {
        result = [[CalcBackend sharedBackend] makeUntitledCalcWithKml: [absoluteURL path] error:outError];
        if (result)
        {
            CalcAppController * appDelegate = [NSApp delegate];
            [appDelegate populateChangeKmlMenu];
        }
        else
        {
//            if (outError)
//                *outError = [NSError errorWithDomain:[[NSBundle mainBundle] bundleIdentifier] code:-1 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:NSLocalizedString(@"Calculator template file could not be read because it contained error(s).",@""), NSLocalizedDescriptionKey, NSLocalizedString(@"The chosen calculator template file contains errors.",@""), NSLocalizedFailureReasonErrorKey, nil]];
        }
        return result;
    }

    // Default action for other types
    return [super readFromURL:absoluteURL ofType:aType error:outError];
}

- (BOOL)writeToURL:(NSURL *)absoluteURL ofType:(NSString *)aType error:(NSError **)outError
{
    BOOL result = NO;
    if ([aType hasPrefix: @"com.dw.emu48-state"])
    {
        NSWindow * window = [calcView window];
        if(window) {
            Chipset.nPosX = window.frame.origin.x;
            Chipset.nPosY = window.frame.origin.y;
        }
        [[NSFileManager defaultManager] changeCurrentDirectoryPath: [[NSBundle mainBundle] bundlePath]];
        result = [[CalcBackend sharedBackend] saveStateAs:[absoluteURL path] error:outError];
        return result;
    }
    return result;
    //return [super writeToURL:absoluteURL ofType:aType error:outError];
}

//- (BOOL)saveToURL:(NSURL *)absoluteURL ofType:(NSString *)aType forSaveOperation:(NSSaveOperationType)saveOperation error:(NSError **)outError
//{
//    BOOL result = [super saveToURL:absoluteURL ofType:aType forSaveOperation:saveOperation error:outError];
//    if (result)
//        [self updateChangeCount: NSChangeDone];
//    return result;
//}

- (void)saveToURL:(NSURL *)absoluteURL ofType:(NSString *)aType forSaveOperation:(NSSaveOperationType)saveOperation completionHandler:(void (^)(NSError *errorOrNil))completionHandler
{
    [super saveToURL:absoluteURL ofType:aType forSaveOperation:saveOperation completionHandler:^(NSError *errorOrNil) {
        if (errorOrNil == nil) {
            [self updateChangeCount: NSChangeDone];
            if(self->mustClose)
                [self close];
        }
        self->mustClose = false;
        if(completionHandler)
            completionHandler(errorOrNil);
    }];
}

// Folder for calculators saved without asking for a name; nil if it cannot be created.
+ (NSURL *)stateFolderURL
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *support = [[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *folder = [[support URLByAppendingPathComponent: CALC_USER_PATH] URLByAppendingPathComponent: CALC_STATE_PATH];
    NSError *error = nil;
    if (folder && [fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:&error])
        return folder;
    NSLog(@"%@", error);
    return nil;
}

// Where a calculator that was never saved goes: state.e48, or the first free
// "state N.e48", so it cannot replace another saved calculator.
+ (NSURL *)defaultFileURL
{
    NSURL *folder = [self stateFolderURL];
    NSString *baseName = [CALC_DEFAULT_STATE stringByDeletingPathExtension];
    NSURL *url = [folder URLByAppendingPathComponent: CALC_DEFAULT_STATE];
    int number;
    for (number = 2; [[NSFileManager defaultManager] fileExistsAtPath: [url path]]; ++number)
    {
        NSString *fileName = [NSString stringWithFormat: @"%@ %d", baseName, number];
        url = [folder URLByAppendingPathComponent: [fileName stringByAppendingPathExtension: [CALC_DEFAULT_STATE pathExtension]]];
    }
    return url;
}

// State file type of the running calculator model.
+ (NSString *)stateFileType
{
    switch (cCurrentRomType)
    {
        case '6':
        case 'A':   // HP38G
            return @"com.dw.emu48-state-e38";
        case 'E':   // HP39/40G
            return @"com.dw.emu48-state-e39";
        case 'X':   // HP49G
            return @"com.dw.emu48-state-e49";
        default:    // HP48SX/GX
            return @"com.dw.emu48-state-e48";
    }
}

// Saves to the calculator's own file, or to defaultFileURL if it has none yet.
- (void)saveStateWithCompletionHandler:(void (^)(NSError *errorOrNil))completionHandler
{
    NSURL *url = [self fileURL] ?: [[self class] defaultFileURL];
    if (url)
        [self saveToURL:url ofType:[[self class] stateFileType] forSaveOperation:NSSaveOperation completionHandler:completionHandler];
    else
        completionHandler([NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil]);
}

// Saves every AutoSaveInterval seconds, so a crash loses little; 0 turns it off.
- (void)startAutoSave
{
    NSTimeInterval interval = [[NSUserDefaults standardUserDefaults] doubleForKey: @"AutoSaveInterval"];
    if (interval <= 0 || autoSaveTimer)
        return;
    __block CalcDocument *document = self;  // not retained; the timer ends with the document
    autoSaveTimer = [[NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) {
        [document autoSave];
    }] retain];
}

- (void)stopAutoSave
{
    [autoSaveTimer invalidate];
    [autoSaveTimer release];
    autoSaveTimer = nil;
}

// Without AutoSaveOnExit the user decides what is saved. Failures are only
// logged: saving on exit reports them.
- (void)autoSave
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey: @"AutoSaveOnExit"] || ![[CalcBackend sharedBackend] canSaveInBackground])
        return;
    [self saveStateWithCompletionHandler:^(NSError *errorOrNil) {
        if (errorOrNil)
            NSLog(@"Periodic save failed: %@", errorOrNil);
    }];
}

// Support saving to a fixed file on exit
- (void)canCloseDocumentWithDelegate:(id)delegate
                 shouldCloseSelector:(SEL)shouldCloseSelector
                         contextInfo:(void *)contextInfo
{
    void (*callback)(id, SEL, NSDocument *, BOOL, void *) = (void (*)(id, SEL, NSDocument *, BOOL, void *))objc_msgSend;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey: @"AutoSaveOnExit"])
    {
        [self saveStateWithCompletionHandler:^(NSError *errorOrNil) {
            if (errorOrNil)
                [self presentError: errorOrNil];
            if (delegate)
                (callback)(delegate, shouldCloseSelector, self, nil == errorOrNil, contextInfo);
        }];
    }
    else
    {
        self->mustClose = true;
        [super canCloseDocumentWithDelegate:delegate shouldCloseSelector:shouldCloseSelector contextInfo:contextInfo];
//        if (delegate)
//            //objc_msgSend(delegate, shouldCloseSelector, self, NO, contextInfo);
//            (callback)(delegate, shouldCloseSelector, self, YES, contextInfo);
//        [super canCloseDocumentWithDelegate:self shouldCloseSelector:@selector(document:shouldClose:contextInfo:) contextInfo:contextInfo];
    }
}

//- (void)document:(NSDocument *)document shouldClose:(BOOL)shouldClose contextInfo:(void *)contextInfo
//{
//    if(shouldClose) {
//        //[self updateChangeCount: NSChangeDone];
//        //[self updateChangeCount: NSChangeCleared];
//        //SwitchToState(SM_INVALID);
//        CalcBackend *backend = [CalcBackend sharedBackend];
//        [backend stop];
//        [self close];
//    }
//}

@end


@implementation CalcDocumentController

// Overriding newDocument: to implement new document from stationery
- (IBAction)newDocument:(id)sender
{
    NSString *path = [sender respondsToSelector: @selector(representedObject)] ? [sender representedObject] : nil;
    if (nil == path)
        return;
    [self openDocumentWithContentsOfURL:[NSURL fileURLWithPath: path] display:YES completionHandler:^(NSDocument *document, BOOL wasOpen, NSError *error) {
        if (document)
            [document setFileType: [CalcDocument stateFileType]];
        else if ([CalcPrefController isMissingRomError: error])
            [self presentError: error];
        else if (error && !([[error domain] isEqualToString: NSCocoaErrorDomain] && NSUserCancelledError == [error code]))
        {
            NSString *reason = [error localizedFailureReason] ?: [error localizedDescription];
            NSString *text = [NSString stringWithFormat: NSLocalizedString(@"The document “%@” could not be opened.",@""), [path lastPathComponent]];
            [self presentError: [NSError errorWithDomain:[error domain] code:[error code] userInfo:@{
                NSLocalizedDescriptionKey: [NSString stringWithFormat: @"%@ %@", text, reason], NSLocalizedFailureReasonErrorKey: reason}]];
        }
    }];
}

// The .kml extension collides system-wide with Apple/Google's public.kml /
// com.google.earth.kml UTI, which macOS prefers over our own com.dw.emu48-kml
// declaration (UTTypeCreatePreferredIdentifierForTag always picks the system
// type). Decide by extension instead of trusting the system's preferred UTI,
// or every Emu48 skin file fails to open with a generic "could not be opened".
- (NSString *)typeForContentsOfURL:(NSURL *)absoluteURL error:(NSError **)outError
{
    NSString *extension = [[absoluteURL pathExtension] lowercaseString];
    if ([extension isEqualToString: @"kml"])
        return @"com.dw.emu48-kml";
    if ([extension isEqualToString: @"m48"])
        return @"com.dw.emu48-state-e48";
    return [super typeForContentsOfURL:absoluteURL error:outError];
}

// The calculator of an m48 document may have used a card in port 2.
- (void)offerCardOfFile:(NSString *)path
{
    if (![[[path pathExtension] lowercaseString] isEqualToString: @"m48"])
        return;
    for (MemoryCard *card in [CardImporter cardsInFile: path])
    {
        if (![[card name] isEqualToString: @"Port 2"])
            continue;
        NSAlert *alert = [[[NSAlert alloc] init] autorelease];
        [alert setMessageText: NSLocalizedString(@"Also use the card of this calculator?",@"")];
        [alert setInformativeText: [NSString stringWithFormat: NSLocalizedString(@"This calculator has a card with %lu KB in port 2. It replaces the card that is chosen in the preferences.",@""), (unsigned long)[card kilobytes]]];
        [alert addButtonWithTitle: NSLocalizedString(@"Use Card",@"")];
        [alert addButtonWithTitle: NSLocalizedString(@"Without Card",@"")];
        if (NSAlertFirstButtonReturn != [alert runModal])
            return;
        NSError *error = nil;
        NSString *file = [CardImporter saveCard:card fromFile:path error:&error];
        CalcPrefController *settings = [[[CalcPrefController alloc] init] autorelease];
        if (file)
        {
            [settings setPort2Writeable: YES];
            [settings setPort2Filename: file];
        }
        else
            [self presentError: error];
    }
}

// The engine (CalcBackend) runs a single calculator; loading another one would
// pull the ROM from under the open one. Returns nil if url may be opened.
- (NSError *)errorForOpeningURL:(NSURL *)url
{
    if (0 == [[self documents] count] || nil != [self documentForURL: url])
        return nil;
    return [NSError errorWithDomain:[[NSBundle mainBundle] bundleIdentifier] code:-1 userInfo:@{
        NSLocalizedDescriptionKey: NSLocalizedString(@"Only one calculator can be open at a time.",@""),
        NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Another calculator is open.",@""),
        NSLocalizedRecoverySuggestionErrorKey: NSLocalizedString(@"Close the open calculator first, then try again.",@"")}];
}

// Saves and closes the open calculator, if there is one, and tells whether that
// was done; without automatic saving the user may cancel it.
- (void)closeCalculatorThen:(void (^)(BOOL closed))next
{
    NSDocument *open = [[self documents] firstObject];
    if (open)
        [open canCloseDocumentWithDelegate:self shouldCloseSelector:@selector(document:shouldClose:contextInfo:) contextInfo:[next copy]];
    else
        next(YES);
}

- (void)document:(NSDocument *)document shouldClose:(BOOL)shouldClose contextInfo:(void *)contextInfo
{
    void (^next)(BOOL closed) = contextInfo;
    if (shouldClose && [[self documents] containsObject: document])
        [document close];
    next(shouldClose);
    [next release];
}

// Another calculator replaces the open one, which comes back if that fails.
- (void)openDocumentWithContentsOfURL:(NSURL *)url display:(BOOL)displayDocument
                    completionHandler:(void (^)(NSDocument *document, BOOL documentWasAlreadyOpen, NSError *error))completionHandler
{
    if ([self documentForURL: url])
    {
        [super openDocumentWithContentsOfURL:url display:displayDocument completionHandler:completionHandler];
        return;
    }
    const BOOL isReplacing = [[self documents] count] > 0;
    [self closeCalculatorThen: ^(BOOL closed) {
        if (!closed)
        {
            completionHandler(nil, NO, [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);
            return;
        }
        NSURL *previous = isReplacing ? [self lastCalculatorURL] : nil;
        [self offerCardOfFile: [url path]];
        [super openDocumentWithContentsOfURL:url display:displayDocument completionHandler:^(NSDocument *document, BOOL wasOpen, NSError *error) {
            completionHandler(document, wasOpen, error);
            if (nil == document && previous)
                [super openDocumentWithContentsOfURL:previous display:YES completionHandler:^(NSDocument *again, BOOL isOpen, NSError *problem) {}];
        }];
    }];
}

- (id)openDocumentWithContentsOfURL:(NSURL *)absoluteURL display:(BOOL)displayDocument error:(NSError **)aOutError
{
    NSError *outError = [self errorForOpeningURL: absoluteURL];
    if (outError)
    {
        if (aOutError)
            *aOutError = outError;
        return nil;
    }
    [self offerCardOfFile: [absoluteURL path]];
    id doc = [super openDocumentWithContentsOfURL:absoluteURL display:displayDocument error:&outError];
    if (aOutError)
        *aOutError = outError;

    return doc;
}

// Every way of opening a file ends up here. A skin is only the template of a
// new calculator: keeping its URL would make saving replace the skin file.
- (NSDocument *)makeDocumentWithContentsOfURL:(NSURL *)url ofType:(NSString *)typeName error:(NSError **)outError
{
    NSDocument *document = [super makeDocumentWithContentsOfURL:url ofType:typeName error:outError];
    if ([typeName isEqualToString: @"com.dw.emu48-kml"])
    {
        [document setFileURL: nil];
        [document setFileModificationDate: nil];
    }
    return document;
}


//// Overriding newDocument: to implement new document from stationery
//- (IBAction)newDocument:(id)sender
//{
//    NSString *path = nil;
//    if ([sender respondsToSelector: @selector(representedObject)])
//    {
//        path = [sender representedObject];
//    }
//    if (path)
//    {
//        //CalcDocument * doc = [self openDocumentWithContentsOfURL:[NSURL fileURLWithPath: path] display:YES error:&err];
//        //id doc = [self makeUntitledDocumentOfType:@"com.dw.emu48-state" error:&err];
//        [self openDocumentWithContentsOfURL:[NSURL fileURLWithPath: path] display:YES completionHandler:^(NSDocument *document, BOOL documentWasAlreadyOpen, NSError *err) {
//            if (nil == document && err)
//            {
//                NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
//                [userInfo setObject:[[NSString stringWithFormat: NSLocalizedString(@"The document “%@” could not be opened.",@""), [path lastPathComponent]] stringByAppendingFormat: @" %@", [err localizedFailureReason]] forKey:NSLocalizedDescriptionKey];
//
//                [userInfo setObject:[err localizedFailureReason]
//                             forKey:NSLocalizedFailureReasonErrorKey];
//
//                NSError *untitledDocError = [NSError errorWithDomain:[err domain] code:[err code] userInfo:userInfo];
//                [self presentError: untitledDocError];
//            }
//            if(document) {
//                NSString * fileType = @"com.dw.emu48-state-e48"; // HP48SX/GX
//                if (cCurrentRomType=='6' || cCurrentRomType=='A') // HP38G
//                    fileType = @"com.dw.emu48-state-e38";
//                if (cCurrentRomType=='E')                // HP39/40G
//                    fileType = @"com.dw.emu48-state-e39";
//                if (cCurrentRomType=='X')                // HP49G
//                    fileType = @"com.dw.emu48-state-e49";
//                document.fileType = fileType;
//            }
//        }];
//    }
//}
//
//
////- (void)openDocumentWithContentsOfURL:(NSURL *)absoluteURL display:(BOOL)displayDocument completionHandler:(void (^)(NSDocument * _Nullable, BOOL, NSError * _Nullable))completionHandler
//- (void)openDocumentWithContentsOfURL:(NSURL *)absoluteURL display:(BOOL)displayDocument
//                    completionHandler:(void (^)(NSDocument *document, BOOL documentWasAlreadyOpen, NSError *error))completionHandler;
////- (id)openDocumentWithContentsOfURL:(NSURL *)absoluteURL display:(BOOL)displayDocument error:(NSError **)aOutError
//{
//    //SwitchToState(SM_INVALID);
//
//    if([[self documents] count] > 0) {
//        // Only one document is allowed
//        CalcDocument * openedDocument = [[self documents] objectAtIndex:0];
//        if(openedDocument) {
//            [openedDocument canCloseDocumentWithDelegate:self shouldCloseSelector:nil contextInfo:nil];
//            //SEL newCalcAction = @selector(newDocument:);
//
//        }
//    } else
//        [self internalOpenDocumentWithContentsOfURL:absoluteURL display:displayDocument completionHandler:completionHandler];
//}
//
////- (id)internalOpenDocumentWithContentsOfURL:(NSURL *)absoluteURL display:(BOOL)displayDocument error:(NSError **)aOutError
//- (void)internalOpenDocumentWithContentsOfURL:(NSURL *)absoluteURL display:(BOOL)displayDocument
//                            completionHandler:(void (^)(NSDocument *document, BOOL documentWasAlreadyOpen, NSError *error))completionHandler
//{
////    NSError *outError = nil;
////    id doc = [super openDocumentWithContentsOfURL:absoluteURL display:displayDocument error:&outError];
////    if (aOutError)
////        *aOutError = outError;
//    [super openDocumentWithContentsOfURL:absoluteURL display:displayDocument completionHandler:^(NSDocument *doc, BOOL documentWasAlreadyOpen, NSError *error) {
//        if (doc)
//        {
//            NSString *type = [doc fileType];
//            if ([type isEqualToString: @"com.dw.emu48-kml"])
//            {
//                [doc setFileURL: nil];
//                [doc setFileModificationDate: nil];
//            }
//        }
//    }];
//}

// Called for every calculator that is opened or saved.
- (void)noteNewRecentDocument:(NSDocument *)aDocument
{
    NSString *type = [aDocument fileType];
    if ([type hasPrefix: @"com.dw.emu48-state"] && [aDocument fileURL])
    {
        [[NSUserDefaults standardUserDefaults] setObject:[[aDocument fileURL] path] forKey:kLastCalculator];
        [self rememberOtherCalculator: [[aDocument fileURL] path]];
        [super noteNewRecentDocument: aDocument];
    }
}

// macOS drops recentDocumentURLs when the app's signature changes, which every
// ad hoc signed build does, so the app keeps track itself.
- (NSURL *)lastCalculatorURL
{
    NSString *path = [[NSUserDefaults standardUserDefaults] stringForKey: kLastCalculator];
    if (path && [[NSFileManager defaultManager] fileExistsAtPath: path])
        return [NSURL fileURLWithPath: path];
    return [[self calculatorsInStateFolder] firstObject];
}

// Calculators saved without asking for a name, the newest first.
- (NSArray *)calculatorsInStateFolder
{
    NSURL *folder = [CalcDocument stateFolderURL];
    NSArray *files = folder ? [[NSFileManager defaultManager] contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL] : @[];
    NSPredicate *isCalculator = [NSPredicate predicateWithFormat: @"pathExtension ==[c] %@", [CALC_DEFAULT_STATE pathExtension]];
    return [[files filteredArrayUsingPredicate: isCalculator] sortedArrayUsingComparator: ^NSComparisonResult(NSURL *a, NSURL *b) {
        NSDate *dateA = nil, *dateB = nil;
        [a getResourceValue:&dateA forKey:NSURLContentModificationDateKey error:NULL];
        [b getResourceValue:&dateB forKey:NSURLContentModificationDateKey error:NULL];
        return [dateB ?: [NSDate distantPast] compare: dateA ?: [NSDate distantPast]];
    }];
}

// Those, and the last ones opened from or saved to other folders.
- (NSArray *)savedCalculators
{
    NSMutableArray *all = [[[self calculatorsInStateFolder] mutableCopy] autorelease];
    for (NSString *path in [[NSUserDefaults standardUserDefaults] stringArrayForKey: kOtherCalculators])
        if ([[NSFileManager defaultManager] fileExistsAtPath: path])
            [all addObject: [NSURL fileURLWithPath: path]];
    return all;
}

- (void)rememberOtherCalculator:(NSString *)path
{
    NSString *folder = [[[CalcDocument stateFolderURL] URLByResolvingSymlinksInPath] path];
    NSString *itsFolder = [[path stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
    if ([itsFolder isEqualToString: folder])
        return;
    NSMutableArray *others = [NSMutableArray arrayWithArray: [[NSUserDefaults standardUserDefaults] stringArrayForKey: kOtherCalculators]];
    [others removeObject: path];
    [others insertObject:path atIndex:0];
    if ([others count] > MAX_OTHER_CALCULATORS)
        [others removeLastObject];
    [[NSUserDefaults standardUserDefaults] setObject:others forKey:kOtherCalculators];
}

- (BOOL)validateUserInterfaceItem:(id <NSValidatedUserInterfaceItem>)anItem
{
    // TODO: Don't use hack for dimming recent items
    if ([anItem action] == @selector(newDocument:)  ||
        [anItem action] == @selector(openDocument:) ||
        [anItem action] == @selector(_openRecentDocument:))
    {
        return ([[self documents] count] < 1);
    }
    return [super validateUserInterfaceItem: anItem];
}
@end
