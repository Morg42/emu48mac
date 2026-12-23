//
//  printer.h
//  emu48
//
//  The infrared printer HP 82240B, which prints on lines of text or graphics.
//

#import "pch.h"
#import <Foundation/Foundation.h>

// Posted on the main thread when lines were added or removed.
extern NSString * const CalcPrinterDidChange;

// Graphics with 8 rows for each printed line; one byte is a column of 8 dots, with
// the top one in the lowest bit.
@interface PrintedGraphics : NSObject
{
    NSMutableArray *rows;
}
- (NSUInteger)width;
- (NSUInteger)height;
- (BOOL)isBlackAtX:(NSUInteger)x y:(NSUInteger)y;
@end

@interface CalcPrinter : NSObject
{
    NSMutableArray *paper;
    NSMutableData  *line;
    NSMutableData  *graphics;
    UINT            graphicsLeft;
    BOOL            isEscape;
    BOOL            endsGraphics;
}
+ (CalcPrinter *)sharedPrinter;

// Everything printed so far: an NSString for a line of text, or PrintedGraphics.
- (NSArray *)paper;
- (void)removeAll;
- (void)printByte:(BYTE)byte;
@end

// A byte that arrived by infrared.
VOID PrintByte(BYTE byte);
