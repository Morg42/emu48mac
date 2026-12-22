//
//  hptext.m
//  emu48
//

#import "hptext.h"
#import "EMU48.H"

// The HP 48 uses ISO 8859-1 with own characters for the codes from 0x80 to 0x9F.
static NSString * const HpCharacters[] = {
    @"\u2220", @"x\u0304", @"\u2207", @"\u221A", @"\u222B", @"\u03A3", @"\u25B6", @"\u03C0",
    @"\u2202", @"\u2264", @"\u2265", @"\u2260", @"\u03B1", @"\u2192", @"\u2190", @"\u2193",
    @"\u2191", @"\u03B3", @"\u03B4", @"\u03B5", @"\u03B7", @"\u03B8", @"\u03BB", @"\u03C1",
    @"\u03C3", @"\u03C4", @"\u03C9", @"\u0394", @"\u03A0", @"\u03A9", @"\u25A0", @"\u221E"
};
#define HP_CHARACTERS_START 0x80

NSString *StringFromHpText(const BYTE *text, NSUInteger length)
{
    NSMutableString *string = [NSMutableString stringWithCapacity: length];
    NSUInteger i;
    for (i = 0; i < length; ++i)
    {
        const UINT own = text[i] - HP_CHARACTERS_START;
        if (own < ARRAYSIZEOF(HpCharacters))
            [string appendString: HpCharacters[own]];
        else
            [string appendFormat: @"%C", (unichar)text[i]];
    }
    return string;
}

NSData *HpTextFromString(NSString *string)
{
    NSMutableString *text = [[[string precomposedStringWithCanonicalMapping] mutableCopy] autorelease];
    NSUInteger i;
    [text replaceOccurrencesOfString:@"\r\n" withString:@"\n" options:NSLiteralSearch range:NSMakeRange(0, [text length])];
    [text replaceOccurrencesOfString:@"\u03B2" withString:@"\u00DF" options:NSLiteralSearch range:NSMakeRange(0, [text length])];
    [text replaceOccurrencesOfString:@"\u03BC" withString:@"\u00B5" options:NSLiteralSearch range:NSMakeRange(0, [text length])];
    for (i = 0; i < ARRAYSIZEOF(HpCharacters); ++i)
        [text replaceOccurrencesOfString:HpCharacters[i] withString:[NSString stringWithFormat: @"%C", (unichar)(HP_CHARACTERS_START + i)]
                                 options:NSLiteralSearch range:NSMakeRange(0, [text length])];

    NSMutableData *data = [NSMutableData dataWithLength: [text length]];
    for (i = 0; i < [text length]; ++i)
    {
        const unichar character = [text characterAtIndex: i];
        ((LPBYTE)[data mutableBytes])[i] = character <= 0xFF ? (BYTE)character : '?';
    }
    return data;
}

// Names of characters after a backslash in ASCII transfers, as in the ROM.
static NSString *CharacterForTransferName(NSString *name)
{
    static NSDictionary *characters = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *names = [@"<) x- .V v/ .S GS |> pi .d <= >= =/ Ga -> <- |v |^ Gg Gd Ge Gn Gh Gl Gr Gs Gt Gw GD PI GW [] oo" componentsSeparatedByString: @" "];
        NSMutableDictionary *all = [@{@"<<": @"\u00AB", @">>": @"\u00BB", @"^o": @"\u00B0", @"Gm": @"\u00B5", @".x": @"\u00D7",
                                      @"Gb": @"\u00DF", @":-": @"\u00F7", @"O/": @"\u00D8"} mutableCopy];
        [names enumerateObjectsUsingBlock:^(NSString *own, NSUInteger i, BOOL *stop) { all[own] = HpCharacters[i]; }];
        characters = all;
    });
    return characters[name];
}

// Replaces names after a backslash, three-digit codes and doubled backslashes.
static NSString *StringFromTransferText(NSString *text)
{
    NSMutableString *string = [NSMutableString stringWithCapacity: [text length]];
    NSUInteger i = 0;
    while (i < [text length])
    {
        const unichar character = [text characterAtIndex: i++];
        if ('\\' == character && i < [text length] && '\\' == [text characterAtIndex: i])
            ++i;
        else if ('\\' == character)
        {
            NSString *name = i + 2 <= [text length] ? [text substringWithRange: NSMakeRange(i, 2)] : nil;
            NSString *code = i + 3 <= [text length] ? [text substringWithRange: NSMakeRange(i, 3)] : nil;
            const BOOL isCode = code && NSNotFound == [code rangeOfCharacterFromSet: [[NSCharacterSet characterSetWithCharactersInString: @"0123456789"] invertedSet]].location;
            const BYTE value = (BYTE)[code intValue];
            NSString *replacement = isCode ? StringFromHpText(&value, 1) : name ? CharacterForTransferName(name) : nil;
            if (replacement)
            {
                [string appendString: replacement];
                i += isCode ? 3 : 2;
                continue;
            }
        }
        [string appendFormat: @"%C", character];
    }
    return string;
}

// Whether the first delimiter is closed by the last character and not before.
static BOOL IsOneObject(NSString *text)
{
    static NSString * const opening = @"\u00AB{[", * const closing = @"\u00BB}]";
    const NSUInteger length = [text length];
    NSMutableString *expected = [NSMutableString string];   // closing delimiters, innermost last
    BOOL inString = NO;
    NSUInteger i;
    if (length < 2)
        return NO;
    if ('\'' == [text characterAtIndex: 0])
        return length > 2 && length - 1 == [text rangeOfString:@"'" options:0 range:NSMakeRange(1, length - 1)].location;
    for (i = 0; i < length; ++i)
    {
        NSString *character = [text substringWithRange: NSMakeRange(i, 1)];
        const NSUInteger kind = [opening rangeOfString: character].location;
        if ([character isEqualToString: @"\""])
            inString = !inString;
        else if (!inString && NSNotFound != kind)
            [expected appendString: [closing substringWithRange: NSMakeRange(kind, 1)]];
        else if (!inString && NSNotFound != [closing rangeOfString: character].location)
        {
            if (![expected hasSuffix: character])
                return NO;
            [expected deleteCharactersInRange: NSMakeRange([expected length] - 1, 1)];
        }
        if (0 == [expected length])
            return length - 1 == i;
    }
    return NO;
}

NSData *HpObjectTextFromString(NSString *string)
{
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *text = [string stringByTrimmingCharactersInSet: space];
    const NSRange header = [text rangeOfString:@"^%%HP:[^;]*;" options:NSRegularExpressionSearch];
    if (NSNotFound != header.location)
        text = [[text substringFromIndex: NSMaxRange(header)] stringByTrimmingCharactersInSet: space];
    if (NSNotFound != header.location || [text containsString: @"\\<<"])
        text = StringFromTransferText(text);
    return IsOneObject(text) ? HpTextFromString(text) : nil;
}
