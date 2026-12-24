//
//  folderplace.h
//  emu48
//
//  A folder of the Mac as a place for transfers.
//

#import "transferplace.h"

@interface FolderPlace : NSObject <TransferPlace>
{
    NSArray *path;
}
- (id)initWithFolder:(NSString *)folder;
- (NSString *)folder;
@end
