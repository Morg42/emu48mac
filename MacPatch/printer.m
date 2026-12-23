//
//  printer.m
//  emu48
//

#import "printer.h"
#import "hptext.h"

#define ESCAPE          0x1B
#define PRINT_LINE      0x04
#define LINE_FEED       0x0A
#define MAX_COLUMNS     166             // of graphics; higher values are commands
#define MAX_ITEMS       10000

NSString * const CalcPrinterDidChange = @"CalcPrinterDidChange";

@interface PrintedGraphics ()
- (void)addRow:(NSData *)columns;
@end

@implementation PrintedGraphics
- (id)init
{
    self = [super init];
    if (self)
        rows = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc
{
    [rows release];
    [super dealloc];
}

- (void)addRow:(NSData *)columns { [rows addObject: columns]; }
- (NSUInteger)width { return [[rows valueForKeyPath: @"@max.length"] unsignedIntegerValue]; }
- (NSUInteger)height { return 8 * [rows count]; }

- (BOOL)isBlackAtX:(NSUInteger)x y:(NSUInteger)y
{
    NSData *columns = rows[y / 8];
    return x < [columns length] && 0 != (((const BYTE *)[columns bytes])[x] & (1 << y % 8));
}
@end


@implementation CalcPrinter

+ (CalcPrinter *)sharedPrinter
{
    static CalcPrinter *printer = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ printer = [[CalcPrinter alloc] init]; });
    return printer;
}

- (id)init
{
    self = [super init];
    if (self)
    {
        paper = [[NSMutableArray alloc] init];
        line = [[NSMutableData alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [paper release];
    [line release];
    [graphics release];
    [super dealloc];
}

- (NSArray *)paper
{
    @synchronized (self) { return [[paper copy] autorelease]; }
}

- (void)postChange
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:CalcPrinterDidChange object:self];
    });
}

- (void)removeAll
{
    @synchronized (self) { [paper removeAllObjects]; }
    [self postChange];
}

- (void)addItem:(id)item
{
    [paper addObject: item];
    if ([paper count] > MAX_ITEMS)
        [paper removeObjectAtIndex: 0];
}

// Lines of graphics that follow each other are one picture.
- (void)printGraphics
{
    PrintedGraphics *picture = [paper lastObject];
    if (![picture isKindOfClass: [PrintedGraphics class]])
    {
        picture = [[[PrintedGraphics alloc] init] autorelease];
        [self addItem: picture];
    }
    [picture addRow: graphics];
    [graphics release];
    graphics = nil;
    endsGraphics = YES;
}

- (void)printLine
{
    // The line feed after graphics prints them, not an empty line.
    if (!endsGraphics || [line length] > 0)
        [self addItem: StringFromHpText([line bytes], [line length])];
    [line setLength: 0];
    endsGraphics = NO;
    [self postChange];
}

- (void)printByte:(BYTE)byte
{
    @synchronized (self)
    {
        if (graphicsLeft > 0)
        {
            [graphics appendBytes:&byte length:1];
            if (0 == --graphicsLeft)
                [self printGraphics];
        }
        else if (isEscape)
        {
            isEscape = NO;
            if (byte > 0 && byte <= MAX_COLUMNS)
            {
                graphicsLeft = byte;
                graphics = [[NSMutableData alloc] init];
            }
            // else a command for the character set or style, which text does not need
        }
        else if (ESCAPE == byte)
            isEscape = YES;
        else if (PRINT_LINE == byte || LINE_FEED == byte)
            [self printLine];
        else
            [line appendBytes:&byte length:1];
    }
}
@end

VOID PrintByte(BYTE byte)
{
    @autoreleasepool { [[CalcPrinter sharedPrinter] printByte: byte]; }
}
