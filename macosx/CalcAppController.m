//
//  CalcAppController.m
//  emu48
//
//  Created by Da Woon Jung on 2009-01-22.
//  Copyright (c) 2009 dwj. All rights reserved.
//  Modified in 2026, see README.md.
//

#import "CalcAppController.h"
#import "CalcBackend.h"
#import "CalcDocument.h"
#import "KmlLogController.h"
#import "CalcPrefPanelController.h"
#import "CalcPrefController.h"
#import "CalcDebugPanelController.h"
#import "SkinImporter.h"
#import "PrinterWindowController.h"
#import "TransferWindowController.h"
#import "printer.h"

VOID UpdateWindowStatus(VOID){}

@interface CalcAppController(Private)
- (CalcPrefPanelController *)prefController;
@end


@implementation CalcAppController

- (IBAction)openROM:(id)sender
{
    NSOpenPanel *oPanel = [NSOpenPanel openPanel];
    [oPanel setResolvesAliases: YES];
    [oPanel setAllowsMultipleSelection: NO];
    [oPanel runModal];
}

- (IBAction)importSkin:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseDirectories: YES];
    [panel setAllowsMultipleSelection: NO];
    [panel setMessage: NSLocalizedString(@"Choose a skin for Emu48: a KML file, or a folder or zip archive with skins.",@"")];
    [panel setPrompt: NSLocalizedString(@"Import",@"")];
    if (NSModalResponseOK == [panel runModal])
        [self importSkinsFrom: [[panel URL] path]];
}

- (void)importSkinsFrom:(NSString *)path
{
    SkinImport *import = [SkinImporter importFrom:path replacing:NO];
    if ([[import existing] count] > 0)
    {
        NSAlert *question = [[[NSAlert alloc] init] autorelease];
        [question setMessageText: NSLocalizedString(@"Replace skins that you already have?",@"")];
        [question setInformativeText: [NSString stringWithFormat: NSLocalizedString(@"These are already there: %@. The replaced ones go to the Trash.",@""), [[import existing] componentsJoinedByString: @", "]]];
        [question addButtonWithTitle: NSLocalizedString(@"Replace",@"")];
        [question addButtonWithTitle: NSLocalizedString(@"Keep",@"")];
        if (NSAlertFirstButtonReturn == [question runModal])
            import = [SkinImporter importFrom:path replacing:YES];
    }
    [[[self prefController] prefModel] refreshCalculators: nil];
    if ([[documentController documents] count] > 0)
        [self populateChangeKmlMenu];
    [self reportImport: import];
}

- (void)reportImport:(SkinImport *)import
{
    const NSUInteger count = [[import installed] count];
    const NSUInteger shown = [[import problems] count] < 6 ? [[import problems] count] : 6;
    NSString *problems = [[[import problems] subarrayWithRange: NSMakeRange(0, shown)] componentsJoinedByString: @"\n"];
    if (shown < [[import problems] count])
        problems = [problems stringByAppendingFormat: NSLocalizedString(@"\n… and %lu more that cannot be used",@""), (unsigned long)([[import problems] count] - shown)];
    if (0 == count && 0 == [problems length])
        return;
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    if (0 == count)
        [alert setMessageText: NSLocalizedString(@"No skin was imported.",@"")];
    else if (1 == count)
        [alert setMessageText: [NSString stringWithFormat: NSLocalizedString(@"The skin “%@” was imported.",@""), [[[import installed][0] lastPathComponent] stringByDeletingPathExtension]]];
    else
        [alert setMessageText: [NSString stringWithFormat: NSLocalizedString(@"%lu skins were imported.",@""), (unsigned long)count]];
    if (count > 0)
        problems = [[NSLocalizedString(@"You find it under Calc > Change Skin.",@"") stringByAppendingString: [problems length] ? @"\n\n" : @""] stringByAppendingString: problems];
    [alert setInformativeText: problems];
    [alert addButtonWithTitle: NSLocalizedString(@"OK",@"")];
    if (1 == count)
        [alert addButtonWithTitle: NSLocalizedString(@"Use Now",@"")];
    if (NSAlertSecondButtonReturn == [alert runModal])
    {
        if ([[documentController documents] count] > 0)
        {
            NSMenuItem *skin = [[[NSMenuItem alloc] init] autorelease];
            [skin setRepresentedObject: [import installed][0]];
            [[CalcBackend sharedBackend] changeKml: skin];
        }
        else
            [self openEmptyCalculatorWithSkin: [import installed][0]];
    }
}

- (IBAction)showPrinter:(id)sender
{
    if (nil == printerController)
        printerController = [[PrinterWindowController alloc] init];
    [printerController showWindow: sender];
}

- (IBAction)showTransfer:(id)sender
{
    if (nil == transferController)
        transferController = [[TransferWindowController alloc] init];
    [transferController showWindow: sender];
}

// The window appears by itself when the calculator prints.
- (void)printerDidChange:(NSNotification *)notification
{
    if ([[[CalcPrinter sharedPrinter] paper] count] > 0 && ![[printerController window] isVisible])
    {
        if (nil == printerController)
            printerController = [[PrinterWindowController alloc] init];
        [[printerController window] orderFront: nil];
    }
}

// Serial ports of the Mac, without those that are none for a cable.
- (NSArray *)serialPorts
{
    NSMutableArray *ports = [NSMutableArray array];
    for (NSString *name in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/dev" error:NULL] sortedArrayUsingSelector: @selector(compare:)])
        if ([name hasPrefix: @"cu."] && ![name hasPrefix: @"cu.Bluetooth"] && ![name hasPrefix: @"cu.debug"] && ![name hasPrefix: @"cu.wlan"])
            [ports addObject: [@"/dev" stringByAppendingPathComponent: name]];
    return ports;
}

// Rebuilds a menu each time it opens.
- (void)menuNeedsUpdate:(NSMenu *)menu
{
    if (menu == newCalcMenu)
        [self updateCalculatorMenu];
    else if (menu == kmlMenu)
        [self populateChangeKmlMenu];
    else
        [self updateSerialPortMenu: menu];
}

- (void)updateSerialPortMenu:(NSMenu *)menu
{
    NSString *chosen = [[NSUserDefaults standardUserDefaults] stringForKey: @"SerialPort"];
    NSArray *ports = [self serialPorts];
    [menu removeAllItems];
    [self addSerialPort:nil title:NSLocalizedString(@"None",@"") toMenu:menu chosen:chosen];
    [menu addItem: [NSMenuItem separatorItem]];
    for (NSString *port in ports)
        [self addSerialPort:port title:[[port lastPathComponent] substringFromIndex: 3] toMenu:menu chosen:chosen];
    if ([chosen length] > 0 && ![ports containsObject: chosen])
        [self addSerialPort:chosen title:[NSString stringWithFormat: NSLocalizedString(@"%@ (not connected)",@""), [chosen lastPathComponent]] toMenu:menu chosen:chosen];
}

- (void)addSerialPort:(NSString *)port title:(NSString *)title toMenu:(NSMenu *)menu chosen:(NSString *)chosen
{
    NSMenuItem *item = [menu addItemWithTitle:title action:@selector(chooseSerialPort:) keyEquivalent:@""];
    [item setTarget: self];
    [item setRepresentedObject: port];
    [item setState: port ? [port isEqualToString: chosen] : 0 == [chosen length]];
}

// The calculator opens the port for its next transfer.
- (IBAction)chooseSerialPort:(id)sender
{
    [[NSUserDefaults standardUserDefaults] setObject:[sender representedObject] forKey:@"SerialPort"];
}

- (void)addSerialPortAndPrinterMenu
{
    NSMenu *calcMenu = [kmlMenu supermenu];
    NSMenu *ports = [[[NSMenu alloc] initWithTitle: NSLocalizedString(@"Serial Port",@"")] autorelease];
    NSMenuItem *item = [calcMenu insertItemWithTitle:[ports title] action:NULL keyEquivalent:@"" atIndex:[calcMenu indexOfItemWithSubmenu: kmlMenu] + 1];
    [ports setDelegate: self];
    [item setSubmenu: ports];
    item = [calcMenu insertItemWithTitle:NSLocalizedString(@"Transfer\u2026",@"") action:@selector(showTransfer:) keyEquivalent:@"" atIndex:[calcMenu indexOfItem: item] + 1];
    [item setTarget: self];
    [[calcMenu insertItemWithTitle:NSLocalizedString(@"Printer",@"") action:@selector(showPrinter:) keyEquivalent:@"" atIndex:[calcMenu indexOfItem: item] + 1] setTarget: self];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(printerDidChange:) name:CalcPrinterDidChange object:nil];
}

// Only one calculator can be open: one menu to switch replaces those for a new
// one, for opening a file and for recent files.
- (void)adjustMenus
{
    NSMenu *fileMenu = [newCalcMenu supermenu];
    NSMenu *calcMenu = [kmlMenu supermenu];
    [[fileMenu itemAtIndex: [fileMenu indexOfItemWithSubmenu: newCalcMenu]] setTitle: NSLocalizedString(@"Switch Calculator",@"")];
    [newCalcMenu setDelegate: self];
    [self updateCalculatorMenu];
    [fileMenu removeItemAtIndex: [fileMenu indexOfItemWithTarget:nil andAction:@selector(openDocument:)]];
    for (NSMenuItem *item in [[[fileMenu itemArray] copy] autorelease])
        if ([item submenu] && [item submenu] != newCalcMenu)       // Open Recent
            [fileMenu removeItem: item];

    const NSInteger skins = [calcMenu indexOfItemWithSubmenu: kmlMenu];
    [[calcMenu itemAtIndex: skins] setTitle: NSLocalizedString(@"Change Skin",@"")];
    [kmlMenu setDelegate: self];
    [[calcMenu insertItemWithTitle:NSLocalizedString(@"Import Skin…",@"") action:@selector(importSkin:) keyEquivalent:@"" atIndex:skins + 1] setTarget: self];
}

- (IBAction)showDebugger:(id)sender
{
    if (nil==debugger)
        debugger = [[CalcDebugPanelController alloc] init];
    [debugger showWindow: sender];
}

- (IBAction)editBreakpoints:(id)sender
{
    if (nil==debugger)
        debugger = [[CalcDebugPanelController alloc] init];
    [debugger editBreakpoints: sender];
}

- (IBAction)showHistory:(id)sender
{
    if (nil==debugger)
        debugger = [[CalcDebugPanelController alloc] init];
    [debugger showHistory: sender];
}

- (IBAction)showPrefs:(id)sender
{
    [[self prefController] showWindow: sender];
}

- (IBAction)showProfiler:(id)sender
{
    if (nil==debugger)
        debugger = [[CalcDebugPanelController alloc] init];
    [debugger showProfiler: sender];
}

- (IBAction)showWoRegisters:(id)sender
{
    if (nil==debugger)
        debugger = [[CalcDebugPanelController alloc] init];
    [debugger showWoRegisters: sender];
}

- (IBAction)turnOnCalc:(id)sender
{
    [[CalcBackend sharedBackend] onPowerKey];
}


- (void) dealloc
{
    [debugger release];
//    [filesToOpen release];
    [kmlLogController release];
    [printerController release];
    [transferController release];
    [prefController release];
    [documentController release];
    [super dealloc];
}


- (CalcPrefPanelController *)prefController
{
    if (nil==prefController)
        prefController = [[CalcPrefPanelController alloc] init];
    return prefController;
}

- (KmlLogController *)kmlLogController;
{
    if (nil == kmlLogController)
    {
        kmlLogController = [[KmlLogController alloc] init];
        [kmlLogController window];
    }
    return kmlLogController;
}


#pragma mark -
#pragma mark NSApplication delegate methods

- (void)applicationWillFinishLaunching:(NSNotification *)aNotification
{
    [CalcPrefController registerDefaults];
    documentController = [[CalcDocumentController alloc] init];
    [self addSerialPortAndPrinterMenu];
    [self adjustMenus];
}

// The app already reopens the last-used calculator itself, in
// applicationOpenUntitledFile: below (governed by the ReloadFiles pref).
// Without this, macOS's own window state restoration runs too and adds a
// second, blank window it can't reconstruct the KML skin for.
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app
{
    return NO;
}

- (void)applicationDidBecomeActive:(NSNotification *)aNotification
{
    [[[self prefController] prefModel] performSelector:@selector(refreshCalculators:) withObject:nil afterDelay:0.0];
}

- (void)reviewChangesAndQuitEnumeration:(NSNumber *)cont
{
    [NSApp replyToApplicationShouldTerminate: [cont boolValue]];
}

//- (void)reviewChangesAndOpenEnumeration:(NSNumber *)cont
//{
//    if ([cont boolValue] && filesToOpen)
//    {
//        [self application:NSApp openFiles:filesToOpen];
//    }
//    [filesToOpen release]; filesToOpen = nil;
//}

- (BOOL)applicationShouldOpenUntitledFile:(NSApplication *)sender
{
    BOOL reloadFiles = [[NSUserDefaults standardUserDefaults] boolForKey: @"ReloadFiles"];
    return reloadFiles;
}
// Reopens the calculator used last, or starts a new one with the default skin.
// Does nothing if a calculator is open.
- (BOOL)applicationOpenUntitledFile:(NSApplication *)app
{
    CalcDocumentController *dc = documentController;
    if (![[NSUserDefaults standardUserDefaults] boolForKey: @"ReloadFiles"] || [[dc documents] count] > 0)
        return YES;

    NSURL *url = [dc lastCalculatorURL];
    if (url)
    {
        NSError *err = nil;
        if ([dc openDocumentWithContentsOfURL:url display:YES error:&err])
            return YES;
        if (err)
            [dc presentError: err];
        if ([CalcPrefController isMissingRomError: err])
            return YES;
    }

    [self openEmptyCalculatorWithSkin: [self defaultSkinPath]];
    return YES;
}

// Clicking the Dock icon brings back a closed calculator, even if another
// window such as the debugger is open. AppKit restores a minimized one.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app
                    hasVisibleWindows:(BOOL)flag
{
    if ([[documentController documents] count] > 0)
        return YES;
    [self applicationOpenUntitledFile: app];
    return NO;
}


#pragma mark -
#pragma mark Dynamic menus

// The skin chosen in the preferences.
- (NSString *)defaultSkinPath
{
    CalcPrefController *settings = [[self prefController] prefModel];
    NSArray *calculators = [settings calculators];
    if (0 == [calculators count])
        return nil;
    NSString *path = [calculators[[settings DefaultCalculator]] objectForKey: @"path"];
    return [path isAbsolutePath] ? path : [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent: path];
}

- (void)openEmptyCalculatorWithSkin:(NSString *)path
{
    NSMenuItem *skin = [[[NSMenuItem alloc] init] autorelease];
    [skin setRepresentedObject: path];
    [documentController newDocument: skin];
}

// Starts with an empty calculator in the skin of the open one.
- (IBAction)openEmptyCalculator:(id)sender
{
    const BOOL isOpen = [[documentController documents] count] > 0;
    [self openEmptyCalculatorWithSkin: isOpen ? [[CalcBackend sharedBackend] skinPath] : [self defaultSkinPath]];
}

- (IBAction)switchCalculator:(id)sender
{
    [documentController openDocumentWithContentsOfURL:[sender representedObject] display:YES completionHandler:^(NSDocument *document, BOOL wasOpen, NSError *error) {
        if (error && !([[error domain] isEqualToString: NSCocoaErrorDomain] && NSUserCancelledError == [error code]))
            [documentController presentError: error];
    }];
}

// All saved calculators, with a check mark at the open one.
- (void)updateCalculatorMenu
{
    NSDocument *open = [[documentController documents] firstObject];
    NSString *openPath = [[[open fileURL] URLByResolvingSymlinksInPath] path];
    [newCalcMenu removeAllItems];
    if (open && nil == openPath)
        [[newCalcMenu addItemWithTitle:[open displayName] action:NULL keyEquivalent:@""] setState: NSControlStateValueOn];
    for (NSURL *file in [documentController savedCalculators])
    {
        NSMenuItem *item = [newCalcMenu addItemWithTitle:[[file lastPathComponent] stringByDeletingPathExtension] action:@selector(switchCalculator:) keyEquivalent:@""];
        [item setTarget: self];
        [item setRepresentedObject: file];
        [item setToolTip: [[file path] stringByAbbreviatingWithTildeInPath]];
        [item setState: [[[file URLByResolvingSymlinksInPath] path] isEqualToString: openPath]];
    }
    if ([newCalcMenu numberOfItems] > 0)
        [newCalcMenu addItem: [NSMenuItem separatorItem]];
    [[newCalcMenu addItemWithTitle:NSLocalizedString(@"Empty Calculator",@"") action:@selector(openEmptyCalculator:) keyEquivalent:@"n"] setTarget: self];
    [[newCalcMenu addItemWithTitle:NSLocalizedString(@"Choose File…",@"") action:@selector(openDocument:) keyEquivalent:@"o"] setTarget: documentController];
}


- (void)populateChangeKmlMenu
{
    CalcBackend *backend = [CalcBackend sharedBackend];
    //[kmlMenu setMenuChangedMessagesEnabled: NO];
    int i;
    int kmlCount = (int)[kmlMenu numberOfItems];
    for (i = 0; i < kmlCount; ++i)
        [kmlMenu removeItemAtIndex: 0];
    NSArray *calculators = [[[self prefController] prefModel] calculators];
    NSDictionary *calc;
    id model;
    NSString *currentModel = [backend currentModel];
    NSString *calcPath;
    NSString *resourcePath = [[NSBundle mainBundle] resourcePath];
    SEL changeKmlAction = @selector(changeKml:);
    kmlCount = (int)[calculators count];
    for (i = 0; i < kmlCount; ++i)
    {
        calc  = [calculators objectAtIndex: i];
        model = [calc objectForKey: @"model"];
        if (![model isEqualToString: currentModel])
            continue;
        calcPath = [calc objectForKey: @"path"];
        if (![calcPath isAbsolutePath])
        {
            calcPath = [resourcePath stringByAppendingPathComponent: calcPath];
        }
        NSMenuItem *mi = [[NSMenuItem alloc] init];
        [mi setTitle: [calc objectForKey: @"title"]];
        [mi setTarget: backend];
        [mi setAction: changeKmlAction];
        [mi setRepresentedObject: calcPath];
        [mi setState: [calcPath isEqualToString: [backend skinPath]]];
        [kmlMenu addItem: mi];
        [mi release];
    }
    //[kmlMenu setMenuChangedMessagesEnabled: YES];
}

- (BOOL)validateMenuItem:(NSMenuItem *)sender
{
    if ([sender action] == @selector(openROM:) ||
        [sender action] == @selector(openObject:) ||
        [sender action] == @selector(saveObject:))
    {
        NSArray *docs = [[NSDocumentController sharedDocumentController] documents];
        BOOL canNew = !(docs && [docs count] > 0);

        if ([sender action] == @selector(openROM:))
        {
            if (!canNew)
                return NO;	// dim if calc already newed
        }
        else if ([sender action] == @selector(openObject:) ||
                 [sender action] == @selector(saveObject:))
        {
            if (canNew)
                return NO;	// dim if there is no calc window
        }
    }

    return YES;
}
@end
