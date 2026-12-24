//
//  remotecalc.m
//  emu48
//

#import "remotecalc.h"
#import "hptext.h"

#define BINARY_HEADER       "HPHP48-"
#define BINARY_HEADER_SIZE  8           // with the letter of the ROM version
#define TEXT_HEADER         "%%HP:"
#define DOSTRING            0x02A2C
#define NIBBLES_BEFORE_TEXT 10          // prolog and length
#define TYPE_DIRECTORY      15
#define MAX_NAME_LENGTH     127

NSString * const RemoteCalculatorErrorDomain = @"RemoteCalculatorErrorDomain";

@implementation TransferItem
- (void)dealloc
{
    self.name = nil;
    self.kind = nil;
    [super dealloc];
}
@end

static BOOL HasPrefix(NSData *data, const char *prefix)
{
    const size_t length = strlen(prefix);
    return [data length] >= length && 0 == memcmp([data bytes], prefix, length);
}

NSData *HpFileFromData(NSData *data)
{
    if (HasPrefix(data, BINARY_HEADER) || HasPrefix(data, TEXT_HEADER))
        return data;
    NSString *string = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (nil == string)
        string = [[[NSString alloc] initWithData:data encoding:NSWindowsCP1252StringEncoding] autorelease];
    NSData *text = string ? HpTextFromString(string) : data;
    // Five nibbles each for the prolog and the length, the lowest nibble first.
    const uint64_t head = DOSTRING | (uint64_t)(NIBBLES_BEFORE_TEXT / 2 + 2 * [text length]) << 20;
    NSMutableData *file = [NSMutableData dataWithBytes:BINARY_HEADER "R" length:BINARY_HEADER_SIZE];
    int i;
    for (i = 0; i < NIBBLES_BEFORE_TEXT / 2; ++i)
    {
        const uint8_t byte = head >> 8 * i;
        [file appendBytes:&byte length:1];
    }
    [file appendData: text];
    return file;
}

uint16_t HpChecksum(const uint8_t *object, NSUInteger nibbles)
{
    uint16_t crc = 0;
    NSUInteger i;
    for (i = 0; i < nibbles; ++i)
    {
        const uint8_t nibble = object[i / 2] >> 4 * (i % 2) & 0xF;
        crc = crc >> 4 ^ ((crc ^ nibble) & 0xF) * 0x1081;
    }
    return crc;
}

// Whether a binary file holds the object with this checksum. The file has whole bytes,
// so an object with an odd number of nibbles is followed by an unused one.
static BOOL FileHasChecksum(NSData *file, uint16_t checksum)
{
    const uint8_t *object = (const uint8_t *)[file bytes] + BINARY_HEADER_SIZE;
    const NSUInteger nibbles = 2 * ([file length] - BINARY_HEADER_SIZE);
    return checksum == HpChecksum(object, nibbles) || checksum == HpChecksum(object, nibbles - 1);
}

// A number in the format STD, in quotes and with the user's fraction mark.
static double NumberFromText(NSString *text)
{
    text = [text stringByTrimmingCharactersInSet: [NSCharacterSet characterSetWithCharactersInString: @"\""]];
    return [[text stringByReplacingOccurrencesOfString:@"," withString:@"."] doubleValue];
}

static NSString *KindOfType(int type)
{
    static NSDictionary *kinds = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kinds = [@{@0: @"Real Number", @1: @"Complex Number", @2: @"String", @3: @"Array", @4: @"Array", @5: @"List", @6: @"Name",
                   @8: @"Program", @9: @"Algebraic", @10: @"Binary Integer", @11: @"Graphics", @12: @"Tagged Object", @13: @"Unit",
                   @14: @"XLIB Name", @15: @"Directory", @16: @"Library", @17: @"Backup", @25: @"Code", @26: @"Library Data"} retain];
    });
    NSString *kind = kinds[@(type)];
    return kind ? kind : [NSString stringWithFormat: @"Type %d", type];
}


@implementation RemoteCalculator

- (id)initWithLink:(SerialLink *)link
{
    self = [super init];
    if (self)
    {
        client = [[KermitClient alloc] initWithLink: link];
        path = [@[@"HOME"] retain];
        ownDepth = -1;
    }
    return self;
}

- (void)dealloc
{
    [client release];
    [path release];
    [super dealloc];
}

- (NSArray *)path { return path; }
- (double)freeMemory { return freeMemory; }

- (void)setPath:(NSArray *)newPath
{
    [path autorelease];
    path = [newPath copy];
}

// Lines such as "2:   { HOME }", with the highest level first. Text of several lines
// follows a line such as "C$ 126 ", which gives its length.
- (NSArray<NSString *> *)levelsOfAnswer:(NSString *)answer
{
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"^(\\d+): *" options:NSRegularExpressionAnchorsMatchLines error:NULL];
    NSArray *matches = [expression matchesInString:answer options:0 range:NSMakeRange(0, [answer length])];
    NSMutableArray *levels = [NSMutableArray array];
    NSUInteger i;
    for (i = 0; i < [matches count]; ++i)
    {
        const NSUInteger start = NSMaxRange([matches[i] range]);
        const NSUInteger end = i + 1 < [matches count] ? [matches[i + 1] range].location : [answer length];
        NSString *level = [answer substringWithRange: NSMakeRange(start, end - start)];
        [levels insertObject:[level stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]] atIndex:0];
    }
    return levels;
}

// Runs a command after removing the results of the one before. Returns the stack, level 1
// first, or nil if the command failed.
- (NSArray<NSString *> *)run:(NSString *)command error:(NSError **)error
{
    const NSInteger left = -1 == ownDepth ? 0 : depth - ownDepth;
    NSString *clean = left > 0 ? [NSString stringWithFormat: @"%ld DROPN ", (long)left] : @"";
    NSData *answer = [client runCommand:HpTextFromString([clean stringByAppendingString: command]) error:error];
    if (nil == answer)
        return nil;
    NSString *text = StringFromHpText([answer bytes], [answer length]);
    NSArray *levels = [self levelsOfAnswer: text];
    depth = [levels count];
    if ([text hasPrefix: @"Error: "])
    {
        NSString *message = [[text substringFromIndex: 7] componentsSeparatedByString: @"\r\n"][0];
        if (error)
            *error = [NSError errorWithDomain:KermitErrorDomain code:KermitErrorRefused userInfo:@{NSLocalizedDescriptionKey: message}];
        return nil;
    }
    return levels;
}

static NSArray *PathFromList(NSString *list)
{
    NSCharacterSet *braces = [NSCharacterSet characterSetWithCharactersInString: @"{} "];
    return [[list stringByTrimmingCharactersInSet: braces] componentsSeparatedByString: @" "];
}

- (BOOL)connectWithError:(NSError **)error
{
    ownDepth = -1;
    NSArray *levels = [self run:@"PATH" error:error];
    if (0 == [levels count])
        return NO;
    ownDepth = depth - 1;
    [self setPath: PathFromList(levels[0])];
    return YES;
}

- (BOOL)closeAndFinishServer:(BOOL)finish error:(NSError **)error
{
    if (-1 != ownDepth && depth > ownDepth && nil == [self run:@"" error:error])
        return NO;
    return !finish || [client finishWithError: error];
}


#pragma mark Directories

- (NSArray<TransferItem *> *)itemsWithError:(NSError **)error
{
    NSArray *levels = [self run:@"RCLF STD MEM \u2192STR VARS SIZE ROT STOF" error:error];
    if ([levels count] < 2)
        return nil;
    freeMemory = NumberFromText(levels[1]);
    if (0 == [levels[0] integerValue])      // DOLIST refuses an empty list
        return @[];

    // STD shows all digits and no separators; STOF restores the user's flags.
    levels = [self run:@"RCLF STD VARS 1 \u00AB DUP BYTES SWAP DROP OVER VTYPE 3 \u2192LIST \u00BB DOLIST \u2192STR SWAP STOF" error:error];
    if (nil == levels)
        return nil;
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"\\{\\s+(\\S+)\\s+([0-9.,]+)\\s+(\\d+)\\s+\\}" options:0 error:NULL];
    NSMutableArray *items = [NSMutableArray array];
    for (NSTextCheckingResult *match in [expression matchesInString:levels[0] options:0 range:NSMakeRange(0, [levels[0] length])])
    {
        const int type = [[levels[0] substringWithRange: [match rangeAtIndex: 3]] intValue];
        TransferItem *item = [[[TransferItem alloc] init] autorelease];
        item.name = [levels[0] substringWithRange: [match rangeAtIndex: 1]];
        item.kind = KindOfType(type);
        item.isDirectory = TYPE_DIRECTORY == type;
        item.size = NumberFromText([levels[0] substringWithRange: [match rangeAtIndex: 2]]);
        [items addObject: item];
    }
    return items;
}

- (BOOL)changeToPath:(NSArray<NSString *> *)newPath error:(NSError **)error
{
    // An unknown name in the list is no error for EVAL.
    NSArray *levels = [self run:[NSString stringWithFormat: @"{ %@ } EVAL PATH", [newPath componentsJoinedByString: @" "]] error:error];
    if (0 == [levels count])
        return NO;
    [self setPath: PathFromList(levels[0])];
    if ([path isEqualToArray: newPath])
        return YES;
    if (error)
        *error = [NSError errorWithDomain:RemoteCalculatorErrorDomain code:RemoteCalculatorErrorNoDirectory userInfo:nil];
    return NO;
}

- (BOOL)makeDirectory:(NSString *)name error:(NSError **)error
{
    return nil != [self run:[NSString stringWithFormat: @"'%@' CRDIR", name] error:error];
}

- (BOOL)removeItem:(TransferItem *)item error:(NSError **)error
{
    return nil != [self run:[NSString stringWithFormat: @"'%@' %@", item.name, item.isDirectory ? @"PGDIR" : @"PURGE"] error:error];
}


#pragma mark Files

// Chooses the format of a transfer, and that a sent file replaces a variable of the same
// name. Returns a command that restores the user's flags, or nil after an error.
- (NSString *)prepareTransferAsBinary:(BOOL)binary error:(NSError **)error
{
    NSArray *levels = [self run:[NSString stringWithFormat: @"-35 FS? -36 FS? -35 %@ -36 SF", binary ? @"SF" : @"CF"] error:error];
    if ([levels count] < 2)
        return nil;
    return [NSString stringWithFormat: @"-35 %@ -36 %@", [levels[1] intValue] ? @"SF" : @"CF", [levels[0] intValue] ? @"SF" : @"CF"];
}

- (BOOL)checkFile:(NSData *)file name:(NSString *)name error:(NSError **)error
{
    NSArray *levels = [self run:[NSString stringWithFormat: @"RCLF STD '%@' BYTES DROP B\u2192R \u2192STR SWAP STOF", name] error:error];
    if (nil == levels)
        return NO;
    if (FileHasChecksum(file, (uint16_t)NumberFromText(levels[0])))
        return YES;
    if (error)
        *error = [NSError errorWithDomain:RemoteCalculatorErrorDomain code:RemoteCalculatorErrorDamaged userInfo:nil];
    return NO;
}

- (NSData *)contentsOfItem:(TransferItem *)item progress:(TransferProgress)progress error:(NSError **)error
{
    NSString *restore = [self prepareTransferAsBinary:YES error:error];
    if (nil == restore)
        return nil;
    NSData *file = [client fetchFile:HpTextFromString(item.name) progress:progress error:error];
    [self run:restore error:NULL];
    return file && HasPrefix(file, BINARY_HEADER) && [self checkFile:file name:item.name error:error] ? file : nil;
}

- (BOOL)writeContents:(NSData *)contents name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    NSData *file = HpFileFromData(contents);
    const BOOL binary = HasPrefix(file, BINARY_HEADER);
    NSString *restore = [self prepareTransferAsBinary:binary error:error];
    if (nil == restore)
        return NO;
    const BOOL sent = [client sendFile:file name:HpTextFromString(name) progress:progress error:error];
    [self run:restore error:NULL];
    return sent && (!binary || [self checkFile:file name:name error:error]);
}

// Letters and digits, not starting with a digit.
- (NSString *)validNameForName:(NSString *)name
{
    NSMutableString *valid = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString: @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"];
    NSUInteger i;
    name = [name stringByDeletingPathExtension];
    for (i = 0; i < [name length] && [valid length] < MAX_NAME_LENGTH; ++i)
        if ([allowed characterIsMember: [name characterAtIndex: i]])
            [valid appendFormat: @"%C", [name characterAtIndex: i]];
    if (0 == [valid length] || [[NSCharacterSet decimalDigitCharacterSet] characterIsMember: [valid characterAtIndex: 0]])
        [valid insertString:@"F" atIndex:0];
    return valid;
}
@end
