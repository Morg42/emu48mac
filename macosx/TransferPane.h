//
//  TransferPane.h
//  emu48
//
//  One side of the transfer window: the directory of a place as a table.
//

#import <Cocoa/Cocoa.h>
#import "transferplace.h"

@class TransferPane;

@protocol TransferPaneDelegate <NSObject>
- (BOOL)isBusy;
- (void)pane:(TransferPane *)pane openPath:(NSArray<NSString *> *)path;
- (void)paneDidChangeSelection:(TransferPane *)pane;
// The user works in this pane now.
- (void)paneDidGetFocus:(TransferPane *)pane;
// Items dragged from the other pane, and files dragged from the Finder.
- (void)pane:(TransferPane *)pane receiveItems:(NSArray<TransferItem *> *)items;
- (void)pane:(TransferPane *)pane receiveFiles:(NSArray<NSURL *> *)files;
// Returns NO if the key means nothing.
- (BOOL)pane:(TransferPane *)pane handleKey:(unichar)key;
@end

@interface TransferPane : NSObject <NSTableViewDataSource, NSTableViewDelegate>
{
    id<TransferPaneDelegate> delegate;      // not retained
    id<TransferPlace>        place;
    NSArray<TransferItem *> *items;
    NSArray<NSString *>     *path;
    NSTableView             *table;
    NSTextField             *title;
    NSTextField             *hint;
    NSView                  *view;
}
// button belongs to the title of the pane.
- (id)initWithDelegate:(id<TransferPaneDelegate>)delegate button:(NSButton *)button;
- (NSView *)view;
- (NSTableView *)table;
- (id<TransferPlace>)place;
- (void)setPlace:(id<TransferPlace>)place;
// Text in place of an empty table.
- (void)setHint:(NSString *)text;
- (NSArray<TransferItem *> *)items;
- (void)showItems:(NSArray<TransferItem *> *)items path:(NSArray<NSString *> *)path;
- (NSArray<TransferItem *> *)selectedItems;
// Returns NO if there is none.
- (BOOL)selectItemNamed:(NSString *)name;
// Opens the selected directory.
- (IBAction)openSelection:(id)sender;
@end
