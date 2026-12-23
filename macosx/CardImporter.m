//
//  CardImporter.m
//  emu48
//

#import "CardImporter.h"
#import "CalcPrefController.h"

#define NIBBLES_PER_KILOBYTE    2048

static BOOL IsCardSize(NSUInteger kilobytes)
{
    return 32 == kilobytes || (kilobytes >= 128 && kilobytes <= 4096 && 0 == (kilobytes & (kilobytes - 1)));
}

@implementation MemoryCard
+ (MemoryCard *)cardWithName:(NSString *)aName nibbles:(NSData *)someNibbles
{
    MemoryCard *card = [[[MemoryCard alloc] init] autorelease];
    card->name = [aName copy];
    card->nibbles = [someNibbles copy];
    return card;
}

- (void)dealloc
{
    [name release];
    [nibbles release];
    [super dealloc];
}

- (NSString *)name { return name; }
- (NSData *)nibbles { return nibbles; }
- (NSUInteger)kilobytes { return [nibbles length] / NIBBLES_PER_KILOBYTE; }

- (BOOL)isEmpty
{
    const uint8_t *data = [nibbles bytes];
    NSUInteger i;
    for (i = 0; i < [nibbles length]; ++i)
        if (data[i])
            return NO;
    return YES;
}
@end


@implementation CardImporter

// A document of m48 has a signature of 16 bytes, the length and name of its skin,
// the length and contents of the chipset, then the nibbles of the main memory
// and both cards. The chipset starts with the window position and model, the
// size of the memory and of card 1 in KB, and that of card 2 in nibbles.
+ (NSArray *)cardsInDocument:(NSData *)document
{
    static const char signature[] = "m48 Document 1";
    const NSUInteger length = [document length];
    const uint8_t *data = [document bytes];
    uint32_t nameLength, chipsetLength, sizes[3];
    NSUInteger position = 16;
    if (length < 64 || 0 != memcmp(data, signature, sizeof(signature) - 1))
        return @[];
    memcpy(&nameLength, data + position, 4);
    position += 4 + (NSUInteger)nameLength;
    if (position + 4 > length)
        return @[];
    memcpy(&chipsetLength, data + position, 4);
    position += 4;
    if (chipsetLength < 24 || position + chipsetLength > length)
        return @[];
    memcpy(sizes, data + position + 8, sizeof(sizes));
    position += chipsetLength;

    const uint64_t memory = (uint64_t)sizes[0] * NIBBLES_PER_KILOBYTE, card1 = (uint64_t)sizes[1] * NIBBLES_PER_KILOBYTE, card2 = sizes[2];
    if (position + memory + card1 + card2 != length)
        return @[];
    return @[[MemoryCard cardWithName:@"Port 1" nibbles:[document subdataWithRange: NSMakeRange(position + memory, card1)]],
             [MemoryCard cardWithName:@"Port 2" nibbles:[document subdataWithRange: NSMakeRange(position + memory + card1, card2)]]];
}

// An image with two nibbles in each byte, the low one first.
+ (NSData *)unpackedImage:(NSData *)image
{
    const uint8_t *packed = [image bytes];
    NSMutableData *nibbles = [NSMutableData dataWithLength: 2 * [image length]];
    uint8_t *target = [nibbles mutableBytes];
    NSUInteger i;
    for (i = 0; i < [image length]; ++i)
    {
        target[2 * i] = packed[i] & 0xF;
        target[2 * i + 1] = packed[i] >> 4;
    }
    return nibbles;
}

+ (NSArray *)cardsInFile:(NSString *)path
{
    NSData *file = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    NSMutableArray *usable = [NSMutableArray array];
    for (MemoryCard *card in [self cardsInDocument: file])
        if (IsCardSize([card kilobytes]) && ![card isEmpty])
            [usable addObject: card];
    if (0 == [usable count] && 0 == [file length] % 1024 && IsCardSize([file length] / 1024))
        [usable addObject: [MemoryCard cardWithName:@"Card" nibbles:[self unpackedImage: file]]];
    return usable;
}

+ (NSString *)saveCard:(MemoryCard *)card fromFile:(NSString *)source error:(NSError **)error
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *folder = [[[CalcPrefController userCalculatorsPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent: @"Cards"];
    NSString *base = [NSString stringWithFormat: @"%@ %@", [[source lastPathComponent] stringByDeletingPathExtension], [card name]];
    NSString *path = [folder stringByAppendingPathComponent: [base stringByAppendingPathExtension: @"card"]];
    int number;
    if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error])
        return nil;
    for (number = 2; [fm fileExistsAtPath: path]; ++number)
        path = [folder stringByAppendingPathComponent: [NSString stringWithFormat: @"%@ %d.card", base, number]];
    return [[card nibbles] writeToFile:path options:NSDataWritingAtomic error:error] ? path : nil;
}
@end
