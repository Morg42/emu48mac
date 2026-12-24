//
//  serverconnection.m
//  emu48
//

#import "serverconnection.h"
#import "hptext.h"

#define LONG_CLEANUP        100         // levels, with which a command may get too long

@implementation ServerConnection

- (id)initWithLink:(SerialLink *)link
{
    self = [super init];
    if (self)
    {
        client = [[KermitClient alloc] initWithLink: link];
        userDepth = -1;
    }
    return self;
}

- (void)dealloc
{
    [client release];
    [super dealloc];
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

// Runs a command after removing the results of the one before. Returns the whole stack,
// level 1 first, or nil if the command failed.
- (NSArray<NSString *> *)run:(NSString *)command error:(NSError **)error
{
    NSInteger left = -1 == userDepth ? 0 : depth - userDepth;
    if (left >= LONG_CLEANUP && [command length] > 0)
    {
        if (nil == [self run:@"" error:error])
            return nil;
        left = 0;
    }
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
            *error = [NSError errorWithDomain:CalculatorErrorDomain code:CalculatorErrorRefused userInfo:@{NSLocalizedDescriptionKey: message}];
        return nil;
    }
    return levels;
}

- (NSArray<NSString *> *)resultsOfCommand:(NSString *)command error:(NSError **)error
{
    if (-1 == userDepth)
    {
        if (nil == [self run:@"DEPTH" error:error])
            return nil;
        userDepth = depth - 1;
    }
    NSArray *levels = [self run:command error:error];
    return levels ? [levels subarrayWithRange: NSMakeRange(0, depth > userDepth ? depth - userDepth : 0)] : nil;
}

// Chooses the format of a transfer, and that a sent file replaces a variable of the same
// name. Returns a command that restores the user's flags, or nil after an error.
- (NSString *)prepareTransferAsBinary:(BOOL)binary error:(NSError **)error
{
    NSArray *levels = [self resultsOfCommand:[NSString stringWithFormat: @"-35 FS? -36 FS? -35 %@ -36 SF", binary ? @"SF" : @"CF"] error:error];
    if ([levels count] < 2)
        return nil;
    return [NSString stringWithFormat: @"-35 %@ -36 %@", [levels[1] intValue] ? @"SF" : @"CF", [levels[0] intValue] ? @"SF" : @"CF"];
}

- (NSData *)fetchFile:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    NSString *restore = [self prepareTransferAsBinary:YES error:error];
    if (nil == restore)
        return nil;
    NSData *file = [client fetchFile:HpTextFromString(name) progress:progress error:error];
    [self run:restore error:NULL];
    return file;
}

- (BOOL)sendFile:(NSData *)file name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    NSString *restore = [self prepareTransferAsBinary:HasPrefix(file, BINARY_HEADER) error:error];
    if (nil == restore)
        return NO;
    const BOOL sent = [client sendFile:file name:HpTextFromString(name) progress:progress error:error];
    [self run:restore error:NULL];
    return sent;
}

- (void)close
{
    if (-1 != userDepth && depth > userDepth)
        [self run:@"" error:NULL];
    [client finishWithError: NULL];
}
@end
