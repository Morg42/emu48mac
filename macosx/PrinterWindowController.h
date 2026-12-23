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
@end
