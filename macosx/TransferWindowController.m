//
//  TransferWindowController.m
//  emu48
//

#import "TransferWindowController.h"
#import "folderplace.h"
#import "emulatedconnection.h"
#import "serial.h"
#import "serverconnection.h"

#define WINDOW_WIDTH    820
#define WINDOW_HEIGHT   480
#define MARGIN          16
#define BAUD_RATE       9600

static NSString * const kFolderSetting = @"TransferFolder";

@implementation TransferWindowController

- (NSButton *)buttonWithTitle:(NSString *)title action:(SEL)action
{
    return [NSButton buttonWithTitle:title target:self action:action];
}

- (void)addPlace:(NSString *)title action:(SEL)action
{
    [[[placeMenu menu] addItemWithTitle:title action:action keyEquivalent:@""] setTarget: self];
}

- (id)init
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, WINDOW_WIDTH, WINDOW_HEIGHT)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:YES] autorelease];
    self = [super initWithWindow: window];
    if (self)
    {
        queue = dispatch_queue_create("emu48.transfer", DISPATCH_QUEUE_SERIAL);
        placeMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [self addPlace:NSLocalizedString(@"Mac Folder",@"") action:@selector(showFolder:)];
        [self addPlace:NSLocalizedString(@"Emulated Calculator",@"") action:@selector(showEmulator:)];
        [[placeMenu menu] addItem: [NSMenuItem separatorItem]];
        [self addPlace:NSLocalizedString(@"Choose Folder\u2026",@"") action:@selector(chooseFolder:)];
        connectButton = [[self buttonWithTitle:NSLocalizedString(@"Disconnect",@"") action:@selector(toggleConnection:)] retain];
        localPane = [[TransferPane alloc] initWithDelegate:self button:placeMenu];
        calculatorPane = [[TransferPane alloc] initWithDelegate:self button:connectButton];
        activePane = localPane;
        actionButtons = [@[
            [self buttonWithTitle:NSLocalizedString(@"Copy (F5)",@"") action:@selector(copySelection:)],
            [self buttonWithTitle:NSLocalizedString(@"New Directory (F7)",@"") action:@selector(makeDirectory:)],
            [self buttonWithTitle:NSLocalizedString(@"Delete (F8)",@"") action:@selector(deleteSelection:)],
            [self buttonWithTitle:NSLocalizedString(@"Refresh",@"") action:@selector(refresh:)],
        ] retain];
        cancelButton = [[self buttonWithTitle:NSLocalizedString(@"Cancel",@"") action:@selector(cancel:)] retain];
        progressBar = [[NSProgressIndicator alloc] init];
        [progressBar setStyle: NSProgressIndicatorStyleBar];
        [progressBar setDisplayedWhenStopped: NO];
        status = [[NSTextField labelWithString: @""] retain];
        [status setLineBreakMode: NSLineBreakByTruncatingTail];
        [status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [status setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];

        NSStackView *panes = [NSStackView stackViewWithViews: @[[localPane view], [calculatorPane view]]];
        [panes setDistribution: NSStackViewDistributionFillEqually];
        [panes setSpacing: MARGIN];
        NSStackView *actions = [NSStackView stackViewWithViews: actionButtons];
        NSStackView *state = [NSStackView stackViewWithViews: @[status, progressBar, cancelButton]];
        NSStackView *all = [NSStackView stackViewWithViews: @[panes, actions, state]];
        [all setOrientation: NSUserInterfaceLayoutOrientationVertical];
        [all setEdgeInsets: NSEdgeInsetsMake(MARGIN, MARGIN, MARGIN, MARGIN)];
        [NSLayoutConstraint activateConstraints: @[
            [[panes widthAnchor] constraintEqualToAnchor:[all widthAnchor] constant:-2 * MARGIN],
            [[state widthAnchor] constraintEqualToAnchor:[all widthAnchor] constant:-2 * MARGIN],
            [[state heightAnchor] constraintGreaterThanOrEqualToAnchor: [cancelButton heightAnchor]],
            [[progressBar widthAnchor] constraintEqualToConstant: 180],
        ]];
        [window setContentView: all];
        [window setContentSize: NSMakeSize(WINDOW_WIDTH, WINDOW_HEIGHT)];
        [window setContentMinSize: NSMakeSize(640, 300)];
        [window setTitle: NSLocalizedString(@"Transfer",@"")];
        [window setReleasedWhenClosed: NO];
        [window setRestorable: NO];
        [window setDelegate: self];
        [window setInitialFirstResponder: [localPane table]];
        [[localPane table] setNextKeyView: [calculatorPane table]];
        [[calculatorPane table] setNextKeyView: [localPane table]];
        [window center];
        [self setWindowFrameAutosaveName: @"TransferWindow"];

        [calculatorPane setHint: NSLocalizedString(@"Choose the port of the cable under Calc > Serial Port and run SERVER on the calculator. Then click Connect.",@"")];
        [calculatorPane setPlace: nil];
        [localPane setHint: NSLocalizedString(@"The emulated calculator has to be open, switched on and idle.",@"")];
        [localPane setPlace: [[[FolderPlace alloc] initWithFolder: [self lastFolder]] autorelease]];
        [self updateControls];
        [self loadPane:localPane selecting:nil];
    }
    return self;
}

- (void)dealloc
{
    [localPane release];
    [calculatorPane release];
    [placeMenu release];
    [connectButton release];
    [actionButtons release];
    [cancelButton release];
    [progressBar release];
    [status release];
    dispatch_release(queue);
    [super dealloc];
}

- (TransferPane *)localPane { return localPane; }
- (TransferPane *)calculatorPane { return calculatorPane; }
- (BOOL)isBusy { return busy; }

static BOOL IsFolder(TransferPane *pane) { return [(id)[pane place] isKindOfClass: [FolderPlace class]]; }

- (NSString *)lastFolder
{
    NSString *folder = [[NSUserDefaults standardUserDefaults] stringForKey: kFolderSetting];
    BOOL isFolder = NO;
    return folder && [[NSFileManager defaultManager] fileExistsAtPath:folder isDirectory:&isFolder] && isFolder ? folder : NSHomeDirectory();
}

- (TransferPane *)otherPane:(TransferPane *)pane { return pane == localPane ? calculatorPane : localPane; }

- (void)updateControls
{
    const BOOL connected = nil != [calculatorPane place];
    const BOOL selected = [[activePane selectedItems] count] > 0;
    const BOOL enabled[] = {selected && connected, nil != [activePane place], selected, YES};
    NSUInteger i;
    for (i = 0; i < [actionButtons count]; ++i)
        [actionButtons[i] setEnabled: !busy && enabled[i]];
    [connectButton setTitle: connected ? NSLocalizedString(@"Disconnect",@"") : NSLocalizedString(@"Connect",@"")];
    [connectButton setEnabled: !busy];
    [placeMenu setEnabled: !busy];
    [placeMenu selectItemAtIndex: IsFolder(localPane) ? 0 : 1];
    [cancelButton setHidden: !busy];
}


#pragma mark Messages

- (NSString *)textForCalculatorError:(NSError *)error
{
    switch ((CalculatorErrorCode)[error code])
    {
        case CalculatorErrorRefused:     return [NSString stringWithFormat: NSLocalizedString(@"The calculator reports: %@",@""), [error localizedDescription]];
        case CalculatorErrorDamaged:     return NSLocalizedString(@"The copy differs from the original. Try again.",@"");
        case CalculatorErrorUnreadable:  return NSLocalizedString(@"This is not in a form that can be read.",@"");
        case CalculatorErrorNoMemory:    return NSLocalizedString(@"The calculator does not have enough free memory.",@"");
        case CalculatorErrorNoDirectory: return NSLocalizedString(@"The directory does not exist any more.",@"");
        case CalculatorErrorBusy:        return NSLocalizedString(@"The emulated calculator has to be open and idle.",@"");
    }
    return [error localizedDescription];
}

- (NSString *)textForError:(NSError *)error
{
    if ([[error domain] isEqualToString: CalculatorErrorDomain])
        return [self textForCalculatorError: error];
    if ([[error domain] isEqualToString: KermitErrorDomain] && KermitErrorNoAnswer == [error code])
        return NSLocalizedString(@"The calculator does not answer. Check the cable, and that it runs SERVER at 9600 baud over the wire.",@"");
    if ([[error domain] isEqualToString: KermitErrorDomain] && KermitErrorRefused == [error code])
        return [NSString stringWithFormat: NSLocalizedString(@"The calculator reports: %@",@""), [error localizedDescription]];
    if ([[error domain] isEqualToString: NSPOSIXErrorDomain] && EBUSY == [error code])
        return NSLocalizedString(@"Another program uses the serial port.",@"");
    return [error localizedDescription];
}

- (BOOL)isCancellation:(NSError *)error
{
    return [[error domain] isEqualToString: KermitErrorDomain] && KermitErrorCancelled == [error code];
}

- (void)showError:(NSError *)error title:(NSString *)title
{
    [status setStringValue: title];
    if ([self isCancellation: error])
    {
        [status setStringValue: NSLocalizedString(@"Cancelled",@"")];
        return;
    }
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText: title];
    [alert setInformativeText: [self textForError: error]];
    [alert runModal];
}

- (BOOL)confirm:(NSString *)question info:(NSString *)info button:(NSString *)button
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText: question];
    [alert setInformativeText: info];
    [alert addButtonWithTitle: button];
    [alert addButtonWithTitle: NSLocalizedString(@"Cancel",@"")];
    return NSAlertFirstButtonReturn == [alert runModal];
}

// Returns nil if the user cancels or enters nothing.
- (NSString *)askForName:(NSString *)question info:(NSString *)info proposal:(NSString *)proposal
{
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    NSTextField *field = [[[NSTextField alloc] initWithFrame: NSMakeRect(0, 0, 230, 24)] autorelease];
    [field setStringValue: proposal];
    [alert setMessageText: question];
    [alert setInformativeText: info];
    [alert setAccessoryView: field];
    [alert addButtonWithTitle: NSLocalizedString(@"OK",@"")];
    [alert addButtonWithTitle: NSLocalizedString(@"Cancel",@"")];
    [[alert window] setInitialFirstResponder: field];
    if (NSAlertFirstButtonReturn != [alert runModal])
        return nil;
    return [[field stringValue] length] > 0 ? [field stringValue] : nil;
}


#pragma mark Work in the background

// Runs work in the background and then completion on the main thread; work returns an
// error or nil.
- (void)perform:(NSString *)description work:(NSError *(^)(void))work completion:(void (^)(NSError *error))completion
{
    busy = YES;
    cancelled = NO;
    [status setStringValue: description];
    [progressBar setIndeterminate: YES];
    [progressBar startAnimation: nil];
    [self updateControls];
    dispatch_async(queue, ^{
        @autoreleasepool
        {
            NSError *error = [work() retain];
            dispatch_async(dispatch_get_main_queue(), ^{
                busy = NO;
                [progressBar stopAnimation: nil];
                [status setStringValue: @""];
                completion([error autorelease]);
                [self updateControls];
            });
        }
    });
}

- (TransferProgress)progressOfBytes:(double)total
{
    return [[^BOOL(NSUInteger done) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [progressBar setIndeterminate: NO];
            [progressBar setMaxValue: fmax(1, total)];
            [progressBar setDoubleValue: done];
        });
        return !cancelled;
    } copy] autorelease];
}

- (IBAction)cancel:(id)sender
{
    cancelled = YES;
    [status setStringValue: NSLocalizedString(@"Cancelling\u2026",@"")];
}

- (void)loadPane:(TransferPane *)pane selecting:(NSString *)name
{
    [self loadPane:pane path:nil selecting:name];
}

// path is nil for the current directory.
- (void)loadPane:(TransferPane *)pane path:(NSArray *)path selecting:(NSString *)name
{
    id<TransferPlace> place = [pane place];
    __block NSArray *items = nil;
    if (nil == place)
        return;
    [self perform:NSLocalizedString(@"Reading the directory\u2026",@"") work:^NSError *{
        NSError *error = nil;
        if (nil == path || [place changeToPath:path error:&error])
            items = [[place itemsWithError: &error] retain];
        return items ? nil : error;
    } completion:^(NSError *error) {
        if (items)
            [pane showItems:[items autorelease] path:[place path]];
        if (items && name)
            [pane selectItemNamed: name];
        if (items && [(id)place isKindOfClass: [FolderPlace class]])
            [[NSUserDefaults standardUserDefaults] setObject:[(FolderPlace *)place folder] forKey:kFolderSetting];
        else if (items)
            [status setStringValue: [NSString stringWithFormat: NSLocalizedString(@"%@ bytes free in this calculator",@""),
                [NSNumberFormatter localizedStringFromNumber:@([(CalculatorPlace *)place freeMemory]) numberStyle:NSNumberFormatterDecimalStyle]]];
        if (nil == items)
            [self showError:error title:NSLocalizedString(@"Cannot read the directory",@"")];
    }];
}


#pragma mark Connection

- (IBAction)toggleConnection:(id)sender
{
    if (busy)
        return;
    if ([calculatorPane place])
        [self disconnect];
    else
        [self connect];
}

- (void)connect
{
    NSString *device = [[NSUserDefaults standardUserDefaults] stringForKey: @"SerialPort"];
    if (0 == [device length])
    {
        [self showError:[NSError errorWithDomain:NSCocoaErrorDomain code:0 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Choose the port of the cable under Calc > Serial Port.",@"")}]
                  title:NSLocalizedString(@"No serial port",@"")];
        return;
    }
    __block CalculatorPlace *calculator = nil;
    [self perform:NSLocalizedString(@"Connecting\u2026",@"") work:^NSError *{
        NSError *error = nil;
        BorrowSerialDevice(device);
        SerialLink *link = [[[SerialLink alloc] initWithDevice:device baudRate:BAUD_RATE error:&error] autorelease];
        if (nil == link)
            return error;
        calculator = [[CalculatorPlace alloc] initWithConnection: [[[ServerConnection alloc] initWithLink: link] autorelease]];
        return [calculator connectWithError: &error] ? nil : error;
    } completion:^(NSError *error) {
        if (error)
            [self showError:error title:NSLocalizedString(@"Cannot connect to the calculator",@"")];
        else
        {
            [calculatorPane setPlace: calculator];
            [self loadPane:calculatorPane selecting:nil];
        }
        [calculator release];
        if (error)
            ReturnSerialDevice();
    }];
}

- (void)disconnect
{
    CalculatorPlace *calculator = (CalculatorPlace *)[calculatorPane place];
    [self perform:NSLocalizedString(@"Disconnecting\u2026",@"") work:^NSError *{
        [calculator disconnect];
        return nil;
    } completion:^(NSError *error) {
        [calculatorPane setPlace: nil];
        ReturnSerialDevice();
    }];
}

- (BOOL)windowShouldClose:(NSWindow *)sender
{
    if (busy)
        NSBeep();
    return !busy;
}

- (void)windowWillClose:(NSNotification *)notification
{
    if ([calculatorPane place])
        [self disconnect];
}


#pragma mark Copying

// What the file of an object becomes on the Mac: text for a string, else the object.
- (NSData *)macContents:(NSData *)file name:(NSString **)name
{
    NSString *text = TextFromHpFile(file);
    *name = [*name stringByAppendingPathExtension: text ? @"txt" : @"hp"];
    return text ? [text dataUsingEncoding: NSUTF8StringEncoding] : file;
}

- (void)finishCopyTo:(TransferPane *)target name:(NSString *)name
{
    [self loadPane:target selecting:name];
}

// Copies the first of the items, then the others. lastName is the copy made before.
- (void)copyItems:(NSArray<TransferItem *> *)items from:(id<TransferPlace>)source to:(TransferPane *)target lastName:(NSString *)lastName
{
    TransferItem *item = [items firstObject];
    if (nil == item)
    {
        [self finishCopyTo:target name:lastName];
        return;
    }
    __block NSData *contents = nil;
    [self perform:[NSString stringWithFormat: NSLocalizedString(@"Reading %@\u2026",@""), item.name] work:^NSError *{
        NSError *error = nil;
        contents = [[source contentsOfItem:item progress:[self progressOfBytes: item.size] error:&error] retain];
        return contents ? nil : error;
    } completion:^(NSError *error) {
        if (error)
        {
            [self showError:error title:[NSString stringWithFormat: NSLocalizedString(@"Cannot read \u201C%@\u201D",@""), item.name]];
            [self finishCopyTo:target name:lastName];
            return;
        }
        NSString *name = item.name;
        NSData *file = [contents autorelease];
        if (IsFolder(target))
            file = [self macContents:file name:&name];
        [self writeContents:file name:name to:target completion:^(NSString *writtenName) {
            if (writtenName)
                [self copyItems:[items subarrayWithRange: NSMakeRange(1, [items count] - 1)] from:source to:target lastName:writtenName];
            else
                [self finishCopyTo:target name:lastName];
        }];
    }];
}

// Asks for another name if the place does not accept this one, and before replacing. The
// completion gets the name of the copy, or nil if there is none.
- (void)writeContents:(NSData *)contents name:(NSString *)name to:(TransferPane *)target completion:(void (^)(NSString *name))completion
{
    id<TransferPlace> place = [target place];
    NSString *valid = [place validNameForName: name];
    if (!IsFolder(target) && ![valid isEqualToString: [name stringByDeletingPathExtension]])
        valid = [self askForName:[NSString stringWithFormat: NSLocalizedString(@"Name of \u201C%@\u201D in the calculator",@""), name]
                            info:NSLocalizedString(@"The HP 48 does not accept all characters in names.",@"") proposal:valid];
    if (nil == valid)
    {
        completion(nil);
        return;
    }
    if ([[[target items] valueForKey: @"name"] containsObject: valid]
        && ![self confirm:[NSString stringWithFormat: NSLocalizedString(@"Replace \u201C%@\u201D?",@""), valid]
                     info:NSLocalizedString(@"There is already something with this name. It will be lost.",@"") button:NSLocalizedString(@"Replace",@"")])
    {
        completion(nil);
        return;
    }
    [self perform:[NSString stringWithFormat: NSLocalizedString(@"Copying %@\u2026",@""), valid] work:^NSError *{
        NSError *error = nil;
        return [place writeContents:contents name:valid progress:[self progressOfBytes: [contents length]] error:&error] ? nil : error;
    } completion:^(NSError *error) {
        if (error)
            [self showError:error title:[NSString stringWithFormat: NSLocalizedString(@"Cannot copy \u201C%@\u201D",@""), valid]];
        completion(error ? nil : valid);
    }];
}

- (void)copyItems:(NSArray<TransferItem *> *)items from:(id<TransferPlace>)source to:(TransferPane *)target
{
    if (busy || 0 == [items count] || nil == [target place])
        return;
    // A directory of the calculator is an object, but a folder of the Mac is no file.
    if (!IsFolder(target) && [(id)source isKindOfClass: [FolderPlace class]] && [[items valueForKey: @"isDirectory"] containsObject: @YES])
    {
        [self showError:[NSError errorWithDomain:NSCocoaErrorDomain code:0 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Open the folder and select the files in it.",@"")}]
                  title:NSLocalizedString(@"Folders cannot be copied to the calculator",@"")];
        return;
    }
    [self copyItems:items from:source to:target lastName:nil];
}

- (IBAction)copySelection:(id)sender
{
    [self copyItems:[activePane selectedItems] from:[activePane place] to:[self otherPane: activePane]];
}


#pragma mark Other actions

- (IBAction)makeDirectory:(id)sender
{
    TransferPane *pane = activePane;
    id<TransferPlace> place = [pane place];
    if (busy || nil == place)
        return;
    NSString *name = [self askForName:NSLocalizedString(@"Name of the new directory",@"") info:@"" proposal:@"NEW"];
    if (nil == name)
        return;
    [self perform:NSLocalizedString(@"Creating the directory\u2026",@"") work:^NSError *{
        NSError *error = nil;
        return [place makeDirectory:name error:&error] ? nil : error;
    } completion:^(NSError *error) {
        if (error)
            [self showError:error title:NSLocalizedString(@"Cannot create the directory",@"")];
        else
            [self loadPane:pane selecting:name];
    }];
}

- (IBAction)deleteSelection:(id)sender
{
    TransferPane *pane = activePane;
    id<TransferPlace> place = [pane place];
    NSArray<TransferItem *> *items = [pane selectedItems];
    if (busy || 0 == [items count])
        return;
    NSString *names = [[items valueForKey: @"name"] componentsJoinedByString: @", "];
    NSString *info = IsFolder(pane) ? NSLocalizedString(@"It goes to the Trash.",@"") : NSLocalizedString(@"This cannot be undone. A directory is deleted with everything in it.",@"");
    if (![self confirm:[NSString stringWithFormat: NSLocalizedString(@"Delete %@?",@""), names] info:info button:NSLocalizedString(@"Delete",@"")])
        return;
    [self perform:NSLocalizedString(@"Deleting\u2026",@"") work:^NSError *{
        for (TransferItem *item in items)
        {
            NSError *error = nil;
            if (![place removeItem:item error:&error])
                return error;
        }
        return nil;
    } completion:^(NSError *error) {
        if (error)
            [self showError:error title:NSLocalizedString(@"Cannot delete",@"")];
        [self loadPane:pane selecting:nil];
    }];
}

- (IBAction)refresh:(id)sender
{
    if (!busy)
        [self loadPane:activePane selecting:[[[activePane selectedItems] firstObject] name]];
}

- (IBAction)chooseFolder:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    if (busy)
        return;
    [panel setCanChooseFiles: NO];
    [panel setCanChooseDirectories: YES];
    [panel setCanCreateDirectories: YES];
    [panel setDirectoryURL: [NSURL fileURLWithPath: [self lastFolder]]];
    if (NSModalResponseOK == [panel runModal])
        [self showPlace: [[[FolderPlace alloc] initWithFolder: [[panel URL] path]] autorelease]];
    [self updateControls];
}

- (void)showPlace:(id<TransferPlace>)place
{
    [localPane setPlace: nil];
    [localPane setPlace: place];
    [self loadPane:localPane selecting:nil];
}

- (IBAction)showFolder:(id)sender
{
    if (!busy)
        [self showPlace: [[[FolderPlace alloc] initWithFolder: [self lastFolder]] autorelease]];
}

- (IBAction)showEmulator:(id)sender
{
    if (!busy)
        [self showPlace: [[[CalculatorPlace alloc] initWithConnection: [[[EmulatedConnection alloc] init] autorelease]] autorelease]];
}


#pragma mark Panes

- (void)pane:(TransferPane *)pane openPath:(NSArray<NSString *> *)path
{
    if (!busy)
        [self loadPane:pane path:path selecting:nil];
}

- (void)paneDidChangeSelection:(TransferPane *)pane { [self updateControls]; }

- (void)paneDidGetFocus:(TransferPane *)pane
{
    activePane = pane;
    [self updateControls];
}

- (void)pane:(TransferPane *)pane receiveItems:(NSArray<TransferItem *> *)items
{
    [self copyItems:items from:[[self otherPane: pane] place] to:pane];
}

// Files from anywhere: each item is read from its own folder.
- (void)pane:(TransferPane *)pane receiveFiles:(NSArray<NSURL *> *)files
{
    if (0 == [files count])
        return;
    FolderPlace *folder = [[[FolderPlace alloc] initWithFolder: [[files[0] path] stringByDeletingLastPathComponent]] autorelease];
    NSArray *names = [files valueForKey: @"lastPathComponent"];
    NSArray *items = [[folder itemsWithError: NULL] filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"name IN %@", names]];
    if (IsFolder(pane) && [[folder path] isEqualToArray: [[localPane place] path]])
        return;
    [self copyItems:items from:folder to:pane];
}

- (BOOL)pane:(TransferPane *)pane handleKey:(unichar)key
{
    switch (key)
    {
        case NSF5FunctionKey: [self copySelection: nil]; return YES;
        case NSF7FunctionKey: [self makeDirectory: nil]; return YES;
        case NSF8FunctionKey: [self deleteSelection: nil]; return YES;
        case '\t':            [[self window] makeFirstResponder: [[self otherPane: pane] table]]; return YES;
    }
    return NO;
}
@end
