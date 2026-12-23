//
//  PrinterWindowController.h
//  emu48
//
//  Shows the paper of the calculator's infrared printer.
//

#import <Cocoa/Cocoa.h>

@interface PrinterWindowController : NSWindowController
{
    NSTextView *text;
}
- (NSAttributedString *)printedText;

// Prints the paper on a printer of the Mac.
- (NSPrintOperation *)printOperation;
- (IBAction)printDocument:(id)sender;
@end
