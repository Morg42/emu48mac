//
//  transferplace.h
//  emu48
//
//  A place that files can be copied from and to: a calculator or a folder of the Mac.
//

#import <Foundation/Foundation.h>

@interface TransferItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *kind;     // for the user, such as "Program"
@property (nonatomic, assign) double size;      // in bytes; the HP 48 counts half ones
@property (nonatomic, assign) BOOL isDirectory;
@end

// Returns NO to cancel.
typedef BOOL (^TransferProgress)(NSUInteger bytes);

// The methods may take long, so they belong on a background thread, one at a time.
// They work in the current directory.
@protocol TransferPlace <NSObject>
// From the topmost directory to the current one.
- (NSArray<NSString *> *)path;
- (NSArray<TransferItem *> *)itemsWithError:(NSError **)error;
- (BOOL)changeToPath:(NSArray<NSString *> *)path error:(NSError **)error;
- (BOOL)makeDirectory:(NSString *)name error:(NSError **)error;
- (BOOL)removeItem:(TransferItem *)item error:(NSError **)error;
- (NSData *)contentsOfItem:(TransferItem *)item progress:(TransferProgress)progress error:(NSError **)error;
// Replaces an item of the same name.
- (BOOL)writeContents:(NSData *)contents name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error;
// The nearest name that the place accepts.
- (NSString *)validNameForName:(NSString *)name;
@end
