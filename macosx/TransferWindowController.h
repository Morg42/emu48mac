//
//  TransferWindowController.h
//  emu48
//
//  Copies files between a real HP 48GX in SERVER mode at the port chosen under
//  Calc > Serial Port, and a folder of the Mac or the emulated calculator.
//

#import <Cocoa/Cocoa.h>
#import "TransferPane.h"

@interface TransferWindowController : NSWindowController <TransferPaneDelegate, NSWindowDelegate>
{
    TransferPane        *localPane;         // a folder of the Mac or the emulated calculator
    TransferPane        *calculatorPane;
    TransferPane        *activePane;        // one of both: the source of a copy
    NSPopUpButton       *placeMenu;         // what localPane shows
    NSButton            *connectButton;
    NSArray<NSButton *> *actionButtons;
    NSButton            *cancelButton;
    NSProgressIndicator *progressBar;
    NSTextField         *status;
    dispatch_queue_t     queue;             // for everything that uses a place
    BOOL                 busy;
    BOOL                 cancelled;
}
- (TransferPane *)localPane;
- (TransferPane *)calculatorPane;

// The copy goes from the pane used last to the other one.
- (IBAction)copySelection:(id)sender;
- (IBAction)makeDirectory:(id)sender;
- (IBAction)deleteSelection:(id)sender;
- (IBAction)refresh:(id)sender;
- (IBAction)cancel:(id)sender;
- (IBAction)chooseFolder:(id)sender;
- (IBAction)showFolder:(id)sender;
- (IBAction)showEmulator:(id)sender;
// Connects, or ends the SERVER mode of the calculator and frees the port.
- (IBAction)toggleConnection:(id)sender;
@end
