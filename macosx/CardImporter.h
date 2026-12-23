//
//  CardImporter.h
//  emu48
//
//  Reads memory cards for port 2 from files of other emulators.
//

#import <Foundation/Foundation.h>

@interface MemoryCard : NSObject
{
    NSString *name;
    NSData   *nibbles;
}
- (NSString *)name;             // such as "Port 1"
- (NSData *)nibbles;            // one byte for each nibble, as in a card image
- (NSUInteger)kilobytes;
- (BOOL)isEmpty;
@end

@interface CardImporter : NSObject

// Cards in a document of the emulator m48 or in a packed card image. An empty
// array means that the file has none.
+ (NSArray *)cardsInFile:(NSString *)path;

// Saves a card as an image in the user's card folder; returns its path.
+ (NSString *)saveCard:(MemoryCard *)card fromFile:(NSString *)source error:(NSError **)error;
@end
