//
//  calcplace.m
//  emu48
//

#import "calcplace.h"
#import "hptext.h"

#define DOSTRING            0x02A2C
#define NIBBLES_BEFORE_TEXT 10          // prolog and length
#define TYPE_DIRECTORY      15
#define MAX_NAME_LENGTH     32          // commands with the name must fit into a packet
#define MEMORY_RESERVE      500         // bytes the calculator needs besides the file

NSString * const CalculatorErrorDomain = @"CalculatorErrorDomain";

@implementation TransferItem
- (void)dealloc
{
    self.name = nil;
    self.kind = nil;
    [super dealloc];
}
@end

BOOL HasPrefix(NSData *data, const char *prefix)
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

NSString *TextFromHpFile(NSData *file)
{
    const NSUInteger start = BINARY_HEADER_SIZE + NIBBLES_BEFORE_TEXT / 2;
    if (!HasPrefix(file, BINARY_HEADER) || [file length] < start)
        return nil;
    const uint8_t *bytes = [file bytes];
    const uint8_t *head = bytes + BINARY_HEADER_SIZE;
    const NSUInteger prolog = head[0] | head[1] << 8 | (head[2] & 0xF) << 16;
    const NSUInteger length = ((head[2] >> 4 | head[3] << 4 | head[4] << 12) - NIBBLES_BEFORE_TEXT / 2) / 2;
    NSUInteger i;
    if (DOSTRING != prolog || start + length > [file length])
        return nil;
    for (i = start; i < start + length; ++i)
        if (bytes[i] < ' ' && '\n' != bytes[i] && '\t' != bytes[i])
            return nil;
    return StringFromHpText(bytes + start, length);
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


@implementation CalculatorPlace

- (id)initWithConnection:(id<CalculatorConnection>)newConnection
{
    self = [super init];
    if (self)
    {
        connection = [newConnection retain];
        path = [@[@"HOME"] retain];
    }
    return self;
}

- (void)dealloc
{
    [connection release];
    [path release];
    [super dealloc];
}

- (NSArray *)path { return path; }
- (double)freeMemory { return freeMemory; }

- (BOOL)failWith:(CalculatorErrorCode)code error:(NSError **)error
{
    if (error)
        *error = [NSError errorWithDomain:CalculatorErrorDomain code:code userInfo:nil];
    return NO;
}

// The path as left by PATH OBJ→: the number of names, and above it the last one first.
- (BOOL)setPathFromLevels:(NSArray<NSString *> *)levels
{
    const NSInteger count = [[levels firstObject] integerValue];
    if (count < 1 || count >= (NSInteger)[levels count])
        return NO;
    NSCharacterSet *quote = [NSCharacterSet characterSetWithCharactersInString: @"'"];
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *name in [[levels subarrayWithRange: NSMakeRange(1, count)] reverseObjectEnumerator])
        [names addObject: [name stringByTrimmingCharactersInSet: quote]];
    names[0] = @"HOME";                     // a command and no name, unlike the others
    [path autorelease];
    path = [names copy];
    return YES;
}

- (BOOL)connectWithError:(NSError **)error
{
    NSArray *levels = [connection resultsOfCommand:@"PATH OBJ\u2192" error:error];
    return nil != levels && ([self setPathFromLevels: levels] || [self failWith:CalculatorErrorUnreadable error:error]);
}

- (void)disconnect { [connection close]; }


#pragma mark Directories

- (NSArray<TransferItem *> *)itemsWithError:(NSError **)error
{
    NSArray *levels = [connection resultsOfCommand:@"RCLF STD MEM \u2192STR VARS SIZE ROT STOF PATH OBJ\u2192" error:error];
    if (nil == levels)
        return nil;
    const NSUInteger names = [self setPathFromLevels: levels] ? 1 + [path count] : 0;
    if (0 == names || [levels count] < names + 2)
    {
        [self failWith:CalculatorErrorUnreadable error:error];
        return nil;
    }
    freeMemory = NumberFromText(levels[names + 1]);
    const NSInteger count = [levels[names] integerValue];
    if (0 == count)                         // DOLIST refuses an empty list
        return @[];

    // One level for each variable, and their number. STD shows all digits and no
    // separators; STOF restores the user's flags.
    levels = [connection resultsOfCommand:@"RCLF STD VARS 1 \u00AB DUP VTYPE OVER BYTES 4 \u2192LIST \u2192STR \u00BB DOLIST SWAP STOF OBJ\u2192" error:error];
    if (nil == levels)
        return nil;
    if (count >= (NSInteger)[levels count])
    {
        [self failWith:CalculatorErrorUnreadable error:error];
        return nil;
    }
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"^\"\\{ (\\S+) (\\d+)[.,]? # ?\\w+ ([0-9.,]+) \\}\"$" options:0 error:NULL];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *level in [[levels subarrayWithRange: NSMakeRange(1, count)] reverseObjectEnumerator])
    {
        NSTextCheckingResult *match = [expression firstMatchInString:level options:0 range:NSMakeRange(0, [level length])];
        if (nil == match)
            break;
        const int type = [[level substringWithRange: [match rangeAtIndex: 2]] intValue];
        TransferItem *item = [[[TransferItem alloc] init] autorelease];
        item.name = [level substringWithRange: [match rangeAtIndex: 1]];
        item.kind = KindOfType(type);
        item.isDirectory = TYPE_DIRECTORY == type;
        item.size = NumberFromText([level substringWithRange: [match rangeAtIndex: 3]]);
        [items addObject: item];
    }
    if (count != (NSInteger)[items count])
    {
        [self failWith:CalculatorErrorUnreadable error:error];
        return nil;
    }
    return items;
}

// Goes up to the common directory and then down name by name, as a whole path could be too
// long for a command.
- (BOOL)changeToPath:(NSArray<NSString *> *)newPath error:(NSError **)error
{
    NSUInteger common = 0;
    while (common < [path count] && common < [newPath count] && [path[common] isEqualToString: newPath[common]])
        ++common;
    NSArray *down = [newPath subarrayWithRange: NSMakeRange(common, [newPath count] - common)];
    if ([path count] > common && nil == [connection resultsOfCommand:[NSString stringWithFormat: @"1 %lu START UPDIR NEXT", (unsigned long)([path count] - common)] error:error])
        return NO;
    for (NSString *name in down)
        if (nil == [connection resultsOfCommand:name error:error])
            return NO;
    NSArray *levels = [connection resultsOfCommand:@"PATH OBJ\u2192" error:error];
    if (nil == levels)
        return NO;
    if (![self setPathFromLevels: levels])
        return [self failWith:CalculatorErrorUnreadable error:error];
    // An unknown name is no error for the calculator.
    return [path isEqualToArray: newPath] || [self failWith:CalculatorErrorNoDirectory error:error];
}

- (BOOL)makeDirectory:(NSString *)name error:(NSError **)error
{
    return nil != [connection resultsOfCommand:[NSString stringWithFormat: @"'%@' CRDIR", name] error:error];
}

- (BOOL)removeItem:(TransferItem *)item error:(NSError **)error
{
    return nil != [connection resultsOfCommand:[NSString stringWithFormat: @"'%@' %@", item.name, item.isDirectory ? @"PGDIR" : @"PURGE"] error:error];
}


#pragma mark Files

- (BOOL)checkFile:(NSData *)file name:(NSString *)name error:(NSError **)error
{
    NSArray *levels = [connection resultsOfCommand:[NSString stringWithFormat: @"RCLF STD '%@' BYTES DROP B\u2192R \u2192STR SWAP STOF", name] error:error];
    if (nil == levels)
        return NO;
    return FileHasChecksum(file, (uint16_t)NumberFromText(levels[0])) || [self failWith:CalculatorErrorDamaged error:error];
}

- (NSData *)contentsOfItem:(TransferItem *)item progress:(TransferProgress)progress error:(NSError **)error
{
    NSData *file = [connection fetchFile:item.name progress:progress error:error];
    if (nil == file)
        return nil;
    if (!HasPrefix(file, BINARY_HEADER))
        [self failWith:CalculatorErrorUnreadable error:error];
    return HasPrefix(file, BINARY_HEADER) && [self checkFile:file name:item.name error:error] ? file : nil;
}

- (BOOL)writeContents:(NSData *)contents name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    NSData *file = HpFileFromData(contents);
    if (freeMemory > 0 && [file length] + MEMORY_RESERVE > freeMemory)
        return [self failWith:CalculatorErrorNoMemory error:error];
    return [connection sendFile:file name:name progress:progress error:error]
        && (!HasPrefix(file, BINARY_HEADER) || [self checkFile:file name:name error:error]);
}

// Without the characters that delimit objects or are operators, and not starting with a digit.
- (NSString *)validNameForName:(NSString *)name
{
    NSMutableString *valid = [NSMutableString string];
    NSCharacterSet *refused = [NSCharacterSet characterSetWithCharactersInString: @"#[]\"'{}():_\u00AB\u00BB+-*/^\u221A=<>\u2264\u2265\u2260\u2202\u222B!.,;@?\\"];
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger i;
    name = [[name stringByDeletingPathExtension] precomposedStringWithCanonicalMapping];
    for (i = 0; i < [name length] && [valid length] < MAX_NAME_LENGTH; ++i)
    {
        const unichar character = [name characterAtIndex: i];
        NSString *string = [NSString stringWithFormat: @"%C", character];
        const BOOL isKnown = '?' != *(const char *)[HpTextFromString(string) bytes];
        if (isKnown && ![refused characterIsMember: character] && ![space characterIsMember: character])
            [valid appendString: string];
    }
    if (0 == [valid length] || [[NSCharacterSet decimalDigitCharacterSet] characterIsMember: [valid characterAtIndex: 0]])
        [valid insertString:@"F" atIndex:0];
    return valid;
}
@end
