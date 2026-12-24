//
//  TransferPane.m
//  emu48
//

#import "TransferPane.h"
#import "folderplace.h"

#define NAME_WIDTH      150
#define KIND_WIDTH      110
#define SIZE_WIDTH      70

static NSString * const kItemType = @"io.github.morg42.emu48.transfer-item";

// Hands the keys of a file manager to the pane.
@interface TransferTableView : NSTableView
@property (nonatomic, assign) TransferPane *pane;
@end

@interface TransferPane ()
- (BOOL)handleKey:(unichar)key;
- (void)didGetFocus;
@end

@implementation TransferTableView
- (BOOL)becomeFirstResponder
{
    const BOOL accepted = [super becomeFirstResponder];
    if (accepted)
        [self.pane didGetFocus];
    return accepted;
}

- (void)keyDown:(NSEvent *)event
{
    NSString *characters = [event charactersIgnoringModifiers];
    if (0 == [characters length] || ![self.pane handleKey: [characters characterAtIndex: 0]])
        [super keyDown: event];
}
@end


@implementation TransferPane

- (void)addColumn:(NSString *)identifier title:(NSString *)columnTitle width:(CGFloat)width
{
    NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier: identifier] autorelease];
    [column setTitle: columnTitle];
    [column setWidth: width];
    [column setEditable: NO];
    [table addTableColumn: column];
}

- (id)initWithDelegate:(id<TransferPaneDelegate>)newDelegate button:(NSButton *)button
{
    self = [super init];
    if (self)
    {
        delegate = newDelegate;
        TransferTableView *newTable = [[[TransferTableView alloc] initWithFrame: NSZeroRect] autorelease];
        newTable.pane = self;
        table = [newTable retain];
        [self addColumn:@"name" title:NSLocalizedString(@"Name",@"") width:NAME_WIDTH];
        [self addColumn:@"kind" title:NSLocalizedString(@"Kind",@"") width:KIND_WIDTH];
        [self addColumn:@"size" title:NSLocalizedString(@"Size",@"") width:SIZE_WIDTH];
        [table setAllowsMultipleSelection: YES];
        [table setUsesAlternatingRowBackgroundColors: YES];
        [table setColumnAutoresizingStyle: NSTableViewFirstColumnOnlyAutoresizingStyle];
        [table setDataSource: self];
        [table setDelegate: self];
        [table setTarget: self];
        [table setDoubleAction: @selector(openSelection:)];
        [table registerForDraggedTypes: @[kItemType, NSPasteboardTypeFileURL]];
        [table setDraggingSourceOperationMask:NSDragOperationCopy forLocal:YES];
        [table setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];

        NSScrollView *scroll = [[[NSScrollView alloc] init] autorelease];
        [scroll setDocumentView: table];
        [scroll setHasVerticalScroller: YES];
        [scroll setBorderType: NSBezelBorder];

        title = [[NSTextField labelWithString: @""] retain];
        [title setLineBreakMode: NSLineBreakByTruncatingHead];
        [title setFont: [NSFont boldSystemFontOfSize: [NSFont systemFontSize]]];
        [title setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [title setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        hint = [[NSTextField wrappingLabelWithString: @""] retain];
        [hint setAlignment: NSTextAlignmentCenter];
        [hint setTextColor: [NSColor secondaryLabelColor]];
        [hint setSelectable: NO];
        [hint setTranslatesAutoresizingMaskIntoConstraints: NO];

        NSStackView *head = [NSStackView stackViewWithViews: @[title, button]];
        NSStackView *stack = [NSStackView stackViewWithViews: @[head, scroll]];
        [stack setOrientation: NSUserInterfaceLayoutOrientationVertical];
        [stack addSubview: hint];
        [NSLayoutConstraint activateConstraints: @[
            [[head widthAnchor] constraintEqualToAnchor: [stack widthAnchor]],
            [[scroll widthAnchor] constraintEqualToAnchor: [stack widthAnchor]],
            [[hint centerXAnchor] constraintEqualToAnchor: [scroll centerXAnchor]],
            [[hint centerYAnchor] constraintEqualToAnchor: [scroll centerYAnchor]],
            [[hint widthAnchor] constraintEqualToAnchor:[scroll widthAnchor] multiplier:0.8],
        ]];
        view = [stack retain];
    }
    return self;
}

- (void)dealloc
{
    [table setDataSource: nil];
    [table setDelegate: nil];
    [table setTarget: nil];
    ((TransferTableView *)table).pane = nil;
    [table release];
    [title release];
    [hint release];
    [view release];
    [place release];
    [items release];
    [path release];
    [super dealloc];
}

- (NSView *)view { return view; }
- (NSTableView *)table { return table; }
- (id<TransferPlace>)place { return place; }
- (NSArray *)items { return items; }

- (void)setPlace:(id<TransferPlace>)newPlace
{
    [newPlace retain];
    [place release];
    place = newPlace;
    if (nil == place)
        [self showItems:nil path:nil];
}

- (void)updateHint { [hint setHidden: nil != items]; }

- (void)setHint:(NSString *)text
{
    [hint setStringValue: text];
    [self updateHint];
}

- (void)showItems:(NSArray *)newItems path:(NSArray *)newPath
{
    [items autorelease];
    [path autorelease];
    items = [newItems copy];
    path = [newPath copy];
    NSString *text = [[path firstObject] isEqualToString: @"/"] ? [[NSString pathWithComponents: path] stringByAbbreviatingWithTildeInPath] : [path componentsJoinedByString: @" \u203A "];
    [title setStringValue: text ? text : NSLocalizedString(@"HP 48GX",@"")];
    [table deselectAll: nil];
    [table reloadData];
    [table noteNumberOfRowsChanged];        // reloadData counts later, too late for a selection
    [self updateHint];
}


#pragma mark Rows

// The first row leads to the directory above, except in the topmost one.
- (NSInteger)rowsAbove { return items && [path count] > 1 ? 1 : 0; }

- (TransferItem *)itemOfRow:(NSInteger)row
{
    row -= [self rowsAbove];
    return row >= 0 && row < (NSInteger)[items count] ? items[row] : nil;
}

- (NSArray *)itemsOfRows:(NSIndexSet *)rows
{
    NSMutableArray *found = [NSMutableArray array];
    [rows enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) {
        TransferItem *item = [self itemOfRow: row];
        if (item)
            [found addObject: item];
    }];
    return found;
}

- (NSArray *)selectedItems { return [self itemsOfRows: [table selectedRowIndexes]]; }

- (BOOL)selectItemNamed:(NSString *)name
{
    const NSUInteger index = [[items valueForKey: @"name"] indexOfObject: name];
    if (nil == items || NSNotFound == index)
        return NO;
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex: index + [self rowsAbove]] byExtendingSelection:NO];
    [table scrollRowToVisible: index + [self rowsAbove]];
    return YES;
}

- (void)openRow:(NSInteger)row
{
    TransferItem *item = [self itemOfRow: row];
    if (0 == row && [self rowsAbove])
        [delegate pane:self openPath:[path subarrayWithRange: NSMakeRange(0, [path count] - 1)]];
    else if (item.isDirectory)
        [delegate pane:self openPath:[path arrayByAddingObject: item.name]];
}

- (IBAction)openSelection:(id)sender
{
    // A double click on a column title has no row.
    if (sender == table && [table clickedRow] < 0)
        return;
    [self openRow: [table selectedRow]];
}

- (void)didGetFocus { [delegate paneDidGetFocus: self]; }

- (BOOL)handleKey:(unichar)key
{
    if ('\r' == key || NSEnterCharacter == key)
        [self openSelection: nil];
    else if ((NSBackspaceCharacter == key || NSDeleteCharacter == key) && [self rowsAbove])
        [self openRow: 0];
    else
        return [delegate pane:self handleKey:key];
    return YES;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return [items count] + [self rowsAbove]; }

- (NSString *)textOfColumn:(NSString *)column row:(NSInteger)row
{
    TransferItem *item = [self itemOfRow: row];
    if ([column isEqualToString: @"name"])
        return item ? item.name : @"..";
    if ([column isEqualToString: @"kind"])
        return item.kind ? item.kind : @"";
    // The size of a folder of the Mac is not known.
    return 0 == item.size && item.isDirectory ? @"" : item ? [NSNumberFormatter localizedStringFromNumber:@(item.size) numberStyle:NSNumberFormatterDecimalStyle] : @"";
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
    NSTextField *cell = [tableView makeViewWithIdentifier:[column identifier] owner:self];
    if (nil == cell)
    {
        cell = [NSTextField labelWithString: @""];
        [cell setIdentifier: [column identifier]];
        [cell setLineBreakMode: NSLineBreakByTruncatingMiddle];
        if ([[column identifier] isEqualToString: @"size"])
            [cell setAlignment: NSTextAlignmentRight];
    }
    TransferItem *item = [self itemOfRow: row];
    [cell setStringValue: [self textOfColumn:[column identifier] row:row]];
    [cell setFont: nil == item || item.isDirectory ? [NSFont boldSystemFontOfSize: [NSFont systemFontSize]] : [NSFont systemFontOfSize: [NSFont systemFontSize]]];
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification { [delegate paneDidChangeSelection: self]; }


#pragma mark Drag and drop

- (id<NSPasteboardWriting>)tableView:(NSTableView *)tableView pasteboardWriterForRow:(NSInteger)row
{
    TransferItem *item = [self itemOfRow: row];
    if (nil == item || [delegate isBusy])
        return nil;
    NSPasteboardItem *dragged = [[[NSPasteboardItem alloc] init] autorelease];
    [dragged setString:item.name forType:kItemType];
    if ([(id)place isKindOfClass: [FolderPlace class]])
    {
        NSURL *file = [NSURL fileURLWithPath: [[(FolderPlace *)place folder] stringByAppendingPathComponent: item.name]];
        [dragged setString:[file absoluteString] forType:NSPasteboardTypeFileURL];
    }
    return dragged;
}

- (NSDragOperation)tableView:(NSTableView *)tableView validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation
{
    if (nil == items || [delegate isBusy] || [info draggingSource] == table)
        return NSDragOperationNone;
    [tableView setDropRow:-1 dropOperation:NSTableViewDropOn];
    return NSDragOperationCopy;
}

- (BOOL)tableView:(NSTableView *)tableView acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation
{
    NSPasteboard *pasteboard = [info draggingPasteboard];
    if ([[info draggingSource] isKindOfClass: [TransferTableView class]])
    {
        TransferPane *source = ((TransferTableView *)[info draggingSource]).pane;
        NSMutableArray *dragged = [NSMutableArray array];
        for (NSPasteboardItem *item in [pasteboard pasteboardItems])
        {
            const NSUInteger index = [[[source items] valueForKey: @"name"] indexOfObject: [item stringForType: kItemType]];
            if (NSNotFound != index)
                [dragged addObject: [source items][index]];
        }
        [delegate pane:self receiveItems:dragged];
        return [dragged count] > 0;
    }
    NSArray *files = [pasteboard readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    [delegate pane:self receiveFiles:files];
    return [files count] > 0;
}
@end
