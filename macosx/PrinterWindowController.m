//
//  PrinterWindowController.m
//  emu48
//

#import "PrinterWindowController.h"
#import "printer.h"

#define DOT_SIZE        2               // of graphics, in points
#define WINDOW_WIDTH    380
#define WINDOW_HEIGHT   420
#define BUTTON_HEIGHT   44

@implementation PrinterWindowController

- (id)init
{
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, WINDOW_WIDTH, WINDOW_HEIGHT)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:YES] autorelease];
    self = [super initWithWindow: window];
    if (self)
    {
        NSScrollView *scroll = [NSTextView scrollableTextView];
        NSButton *clear = [NSButton buttonWithTitle:NSLocalizedString(@"Clear",@"") target:self action:@selector(clearPaper:)];
        text = [scroll documentView];
        [text setEditable: NO];
        [text setBackgroundColor: [NSColor whiteColor]];     // paper, also in dark mode
        [text setTextContainerInset: NSMakeSize(10, 10)];
        [scroll setFrame: NSMakeRect(0, BUTTON_HEIGHT, WINDOW_WIDTH, WINDOW_HEIGHT - BUTTON_HEIGHT)];
        [scroll setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
        [clear setFrameOrigin: NSMakePoint(WINDOW_WIDTH - NSWidth([clear frame]) - 12, 8)];
        [clear setAutoresizingMask: NSViewMinXMargin];
        [[window contentView] addSubview: scroll];
        [[window contentView] addSubview: clear];
        [window setTitle: NSLocalizedString(@"Printer",@"")];
        [window setReleasedWhenClosed: NO];
        [window setRestorable: NO];
        [window center];
        [self setWindowFrameAutosaveName: @"PrinterWindow"];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(showPaper:) name:CalcPrinterDidChange object:nil];
        [self showPaper: nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver: self];
    [super dealloc];
}

- (NSImage *)imageOfGraphics:(PrintedGraphics *)graphics
{
    const NSUInteger width = [graphics width], height = [graphics height];
    NSBitmapImageRep *dots = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:width * DOT_SIZE pixelsHigh:height * DOT_SIZE
        bitsPerSample:8 samplesPerPixel:1 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceWhiteColorSpace bytesPerRow:0 bitsPerPixel:0] autorelease];
    unsigned char *data = [dots bitmapData];
    NSUInteger x, y;
    for (y = 0; y < height * DOT_SIZE; ++y)
        for (x = 0; x < width * DOT_SIZE; ++x)
            data[y * [dots bytesPerRow] + x] = [graphics isBlackAtX:x / DOT_SIZE y:y / DOT_SIZE] ? 0x20 : 0xFF;
    NSImage *image = [[[NSImage alloc] initWithSize: NSMakeSize(width * DOT_SIZE, height * DOT_SIZE)] autorelease];
    [image addRepresentation: dots];
    return image;
}

- (NSAttributedString *)printedText
{
    NSDictionary *style = @{NSFontAttributeName: [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular], NSForegroundColorAttributeName: [NSColor blackColor]};
    NSMutableAttributedString *all = [[[NSMutableAttributedString alloc] init] autorelease];
    for (id item in [[CalcPrinter sharedPrinter] paper])
    {
        if ([item isKindOfClass: [PrintedGraphics class]])
        {
            NSTextAttachment *picture = [[[NSTextAttachment alloc] init] autorelease];
            [picture setImage: [self imageOfGraphics: item]];
            [all appendAttributedString: [NSAttributedString attributedStringWithAttachment: picture]];
        }
        else
            [all appendAttributedString: [[[NSAttributedString alloc] initWithString:item attributes:style] autorelease]];
        [all appendAttributedString: [[[NSAttributedString alloc] initWithString:@"\n" attributes:style] autorelease]];
    }
    return all;
}

- (void)showPaper:(NSNotification *)notification
{
    [[text textStorage] setAttributedString: [self printedText]];
    [text scrollToEndOfDocument: nil];
}

- (NSPrintOperation *)printOperation
{
    NSPrintInfo *info = [[[NSPrintInfo sharedPrintInfo] copy] autorelease];
    const NSSize page = [info imageablePageBounds].size;
    NSTextView *pages = [[[NSTextView alloc] initWithFrame: NSMakeRect(0, 0, page.width, page.height)] autorelease];
    [info setHorizontallyCentered: NO];
    [info setVerticallyCentered: NO];
    [[pages textStorage] setAttributedString: [self printedText]];
    [pages sizeToFit];
    return [NSPrintOperation printOperationWithView:pages printInfo:info];
}

- (IBAction)printDocument:(id)sender
{
    [[self printOperation] runOperationModalForWindow:[self window] delegate:nil didRunSelector:NULL contextInfo:NULL];
}

- (IBAction)clearPaper:(id)sender
{
    [[CalcPrinter sharedPrinter] removeAll];
}
@end
