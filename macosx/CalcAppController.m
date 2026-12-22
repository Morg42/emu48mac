//
//  CalcAppController.m
//  emu48
//
//  Created by Da Woon Jung on 2009-01-22.
//  Copyright (c) 2009 dwj. All rights reserved.
//

#import "CalcAppController.h"
#import "CalcBackend.h"
#import "CalcDocument.h"
#import "KmlLogController.h"
#import "CalcPrefPanelController.h"
#import "CalcPrefController.h"
#import "CalcDebugPanelController.h"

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
    [self populateNewCalcMenu];
}

// The app already reopens the last-used calculator itself, in
// applicationOpenUntitledFile: below (governed by the ReloadFiles pref).
// Without this, macOS's own window state restoration runs too and adds a
// second, blank window it can't reconstruct the KML skin for.
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app
{
    return NO;
}

// AppKit doesn't ask for an untitled file when it has saved window state to
// restore, for example of the debugger window.
- (void)applicationDidFinishLaunching:(NSNotification *)aNotification
{
    if (0 == [[[NSDocumentController sharedDocumentController] documents] count])
        [self applicationOpenUntitledFile: NSApp];
}

- (void)applicationDidBecomeActive:(NSNotification *)aNotification
{
    [[[self prefController] prefModel] performSelector:@selector(refreshCalculators:) withObject:nil afterDelay:0.0];
    [self populateNewCalcMenu];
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
- (BOOL)applicationOpenUntitledFile:(NSApplication *)app
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey: @"ReloadFiles"])
        return YES;

    NSDocumentController *dc = [NSDocumentController sharedDocumentController];
    for (NSURL *url in [dc recentDocumentURLs])
    {
        if (![url checkResourceIsReachableAndReturnError: NULL])
            continue;
        NSError *err = nil;
        if ([dc openDocumentWithContentsOfURL:url display:YES error:&err])
            return YES;
        if (err)
            [dc presentError: err];
        break;
    }

    if ([newCalcMenu numberOfItems] > 0)
        [dc newDocument: [newCalcMenu itemAtIndex: 0]];
    return YES;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app
                    hasVisibleWindows:(BOOL)flag
{
    return NO;
}


#pragma mark -
#pragma mark Dynamic menus

- (void)populateNewCalcMenu
{
    SEL newCalcAction = @selector(newDocument:);
    //[newCalcMenu setMenuChangedMessagesEnabled: NO];
    int i;
    int calcCount = (int)[newCalcMenu numberOfItems];
    for (i = 0; i < calcCount; ++i)
        [newCalcMenu removeItemAtIndex: 0];
    NSArray *calculators = [[[self prefController] prefModel] calculators];
    int defaultCalc = [[[self prefController] prefModel] DefaultCalculator];
    NSDictionary *calc;
    NSString *calcPath;
    NSString *resourcePath = [[NSBundle mainBundle] resourcePath];
    NSMenuItem *mi;
    calcCount = (int)[calculators count];
    if (calcCount > 0)
    {
        calc = [calculators objectAtIndex: defaultCalc];
        calcPath = [calc objectForKey: @"path"];
        if (![calcPath isAbsolutePath])
        {
            calcPath = [resourcePath stringByAppendingPathComponent: calcPath];
        }
        mi = [[NSMenuItem alloc] init];
        [mi setTitle: [calc objectForKey: @"title"]];
        [mi setAction: newCalcAction];
        [mi setKeyEquivalent: @"n"];
        [mi setRepresentedObject: calcPath];
//        [mi setEnabled: canNew];
        [newCalcMenu addItem: mi];
        [mi release];
        if (calcCount > 1)
            [newCalcMenu addItem: [NSMenuItem separatorItem]];
    }
    for (i = 0; i < calcCount; ++i)
    {
        if (i == defaultCalc)
            continue;
        calc = [calculators objectAtIndex: i];
        calcPath = [calc objectForKey: @"path"];
        if (![calcPath isAbsolutePath])
        {
            calcPath = [resourcePath stringByAppendingPathComponent: calcPath];
        }
        mi = [[NSMenuItem alloc] init];
        [mi setTitle: [calc objectForKey: @"title"]];
        [mi setAction: newCalcAction];
        [mi setRepresentedObject: calcPath];
//        [mi setEnabled: canNew];
        [newCalcMenu addItem: mi];
        [mi release];
    }
    //[newCalcMenu setMenuChangedMessagesEnabled: YES];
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
