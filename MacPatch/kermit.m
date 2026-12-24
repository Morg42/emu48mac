//
//  kermit.m
//  emu48
//

#import "kermit.h"

#define START_OF_PACKET     0x01
#define END_OF_PACKET       0x0D
#define QUOTE               '#'
#define MAX_LENGTH          94
#define SHORT_CHECK         1           // for the first packet of a transaction and its answer
#define LONG_CHECK          3
#define TRIES               5
#define ANSWER_TIMEOUT      4.0
#define COMMAND_TIMEOUT     60.0        // a command may calculate for a while
#define BYTE_TIMEOUT        1.0
#define PAUSE               0.15        // the calculator misses a packet that follows at once

NSString * const KermitErrorDomain = @"KermitErrorDomain";

// Numbers are sent as printable characters.
static uint8_t Printable(NSUInteger number) { return (uint8_t)(number + ' '); }
static NSUInteger Number(uint8_t character) { return (uint8_t)(character - ' '); }

static BOOL IsControl(uint8_t byte) { return (byte & 0x7F) < 0x20 || (byte & 0x7F) == 0x7F; }

@interface KermitPacket : NSObject
@property (nonatomic, assign) NSUInteger number;
@property (nonatomic, assign) char kind;
@property (nonatomic, retain) NSData *data;
@end

@implementation KermitPacket
- (void)dealloc
{
    self.data = nil;
    [super dealloc];
}
@end


static NSData *Checksum(NSData *packet, int type)
{
    const uint8_t *bytes = [packet bytes];
    NSUInteger i, bit;
    if (SHORT_CHECK == type)
    {
        NSUInteger sum = 0;
        for (i = 0; i < [packet length]; ++i)
            sum += bytes[i];
        const uint8_t check = Printable((sum + ((sum & 0xC0) >> 6)) & 0x3F);
        return [NSData dataWithBytes:&check length:1];
    }
    uint16_t crc = 0;
    for (i = 0; i < [packet length]; ++i)
    {
        crc ^= bytes[i];
        for (bit = 0; bit < 8; ++bit)
            crc = crc & 1 ? crc >> 1 ^ 0x8408 : crc >> 1;
    }
    const uint8_t check[] = {Printable(crc >> 12), Printable(crc >> 6 & 0x3F), Printable(crc & 0x3F)};
    return [NSData dataWithBytes:check length:sizeof(check)];
}

// Encodes bytes from position on until limit characters are full; moves position forward.
static NSData *Encode(NSData *data, NSUInteger *position, NSUInteger limit)
{
    NSMutableData *encoded = [NSMutableData dataWithCapacity: limit];
    const uint8_t *bytes = [data bytes];
    for (; *position < [data length]; ++*position)
    {
        const uint8_t byte = bytes[*position];
        const BOOL control = IsControl(byte), quoted = control || QUOTE == (byte & 0x7F);
        const uint8_t pair[] = {QUOTE, control ? byte ^ 0x40 : byte};
        if ([encoded length] + (quoted ? 2 : 1) > limit)
            break;
        [encoded appendBytes:(quoted ? pair : &byte) length:(quoted ? 2 : 1)];
    }
    return encoded;
}

static NSData *Decode(NSData *data)
{
    NSMutableData *decoded = [NSMutableData dataWithCapacity: [data length]];
    const uint8_t *bytes = [data bytes];
    NSUInteger i;
    for (i = 0; i < [data length]; ++i)
    {
        uint8_t byte = bytes[i];
        if (QUOTE == byte && i + 1 < [data length])
        {
            byte = bytes[++i];
            if (IsControl(byte ^ 0x40))
                byte ^= 0x40;
        }
        [decoded appendBytes:&byte length:1];
    }
    return decoded;
}


@implementation KermitClient

- (id)initWithLink:(SerialLink *)newLink
{
    self = [super init];
    if (self)
    {
        link = [newLink retain];
        maxLength = MAX_LENGTH;
    }
    return self;
}

- (void)dealloc
{
    [link release];
    [super dealloc];
}

- (BOOL)failWith:(KermitErrorCode)code message:(NSData *)message error:(NSError **)error
{
    NSDictionary *info = nil;
    if (message)
    {
        NSString *text = [[[NSString alloc] initWithData:message encoding:NSISOLatin1StringEncoding] autorelease];
        info = @{NSLocalizedDescriptionKey: [text stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]]};
    }
    if (error)
        *error = [NSError errorWithDomain:KermitErrorDomain code:code userInfo:info];
    return NO;
}


#pragma mark Packets

- (void)sendPacket:(char)kind number:(NSUInteger)number data:(NSData *)data
{
    const uint8_t header[] = {Printable(2 + [data length] + checkType), Printable(number % 64), kind};
    const uint8_t start = START_OF_PACKET, end = END_OF_PACKET;
    NSMutableData *body = [NSMutableData dataWithBytes:header length:sizeof(header)];
    if (data)
        [body appendData: data];
    NSMutableData *packet = [NSMutableData dataWithBytes:&start length:1];
    [packet appendData: body];
    [packet appendData: Checksum(body, checkType)];
    [packet appendBytes:&end length:1];
    [link write: packet];
}

// Returns nil if no packet starts in time, or if it is damaged.
- (KermitPacket *)readPacketWithTimeout:(NSTimeInterval)seconds
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: seconds];
    int byte;
    do
    {
        byte = [link readByteWithTimeout: fmax(0, [deadline timeIntervalSinceNow])];
        if (-1 == byte && [deadline timeIntervalSinceNow] <= 0)
            return nil;
        if (-1 == byte)
            [NSThread sleepForTimeInterval: 0.01];
    }
    while (START_OF_PACKET != byte);

    NSMutableData *body = [NSMutableData data];
    NSUInteger left = 1;
    while (left > 0)
    {
        byte = [link readByteWithTimeout: BYTE_TIMEOUT];
        if (-1 == byte)
            return nil;
        const uint8_t character = byte;
        left = 0 == [body length] ? Number(character) : left - 1;
        [body appendBytes:&character length:1];
        if (left > MAX_LENGTH)
            return nil;
    }
    if ([body length] < 3 + (NSUInteger)checkType)
        return nil;
    const int type = 'S' == ((const uint8_t *)[body bytes])[2] ? SHORT_CHECK : checkType;
    const NSRange check = NSMakeRange([body length] - type, type);
    if (![[body subdataWithRange: check] isEqualToData: Checksum([body subdataWithRange: NSMakeRange(0, check.location)], type)])
        return nil;

    const uint8_t *bytes = [body bytes];
    KermitPacket *packet = [[[KermitPacket alloc] init] autorelease];
    packet.number = Number(bytes[1]);
    packet.kind = bytes[2];
    packet.data = [body subdataWithRange: NSMakeRange(3, check.location - 3)];
    return packet;
}

// What this side can do: packets of 94 characters, 5 s, no padding, CR, and the long checksum.
- (NSData *)parameters
{
    const uint8_t values[] = {Printable(MAX_LENGTH), Printable(5), Printable(0), '@', Printable(END_OF_PACKET), QUOTE, 'Y', '0' + LONG_CHECK, ' '};
    return [NSData dataWithBytes:values length:sizeof(values)];
}

// Sends a packet until it is acknowledged; other answers are errors.
- (KermitPacket *)deliver:(char)kind number:(NSUInteger)number data:(NSData *)data error:(NSError **)error
{
    int i;
    for (i = 0; i < TRIES; ++i)
    {
        [self sendPacket:kind number:number data:data];
        KermitPacket *answer = [self readPacketWithTimeout: ANSWER_TIMEOUT];
        while (answer && 'Y' == answer.kind && answer.number != number % 64)    // of an earlier try
            answer = [self readPacketWithTimeout: ANSWER_TIMEOUT];
        if (answer && 'E' == answer.kind)
        {
            [self failWith:KermitErrorRefused message:Decode(answer.data) error:error];
            return nil;
        }
        if (answer && 'Y' == answer.kind)
            return answer;
    }
    [self failWith:KermitErrorNoAnswer message:nil error:error];
    return nil;
}

- (void)useParameters:(NSData *)data
{
    if ([data length] > 0)
        maxLength = MIN(MAX_LENGTH, Number(*(const uint8_t *)[data bytes]));
}

// Starts a transaction with a packet of type I or S, which exchanges the parameters.
- (BOOL)exchangeParametersWith:(char)kind error:(NSError **)error
{
    [NSThread sleepForTimeInterval: PAUSE];
    [link discardInput];
    checkType = SHORT_CHECK;
    KermitPacket *answer = [self deliver:kind number:0 data:[self parameters] error:error];
    [self useParameters: answer.data];
    return nil != answer;
}

// Acknowledges a file, or the text a command returns, until its end.
- (NSData *)receiveStartingWith:(KermitPacket *)packet progress:(KermitProgress)progress error:(NSError **)error
{
    NSMutableData *contents = [NSMutableData data];
    NSUInteger expected = 0;
    int failures = 0;
    while (failures < TRIES)
    {
        if (packet && 'E' == packet.kind)
        {
            [self failWith:KermitErrorRefused message:Decode(packet.data) error:error];
            return nil;
        }
        if (nil == packet)
        {
            ++failures;
            [self sendPacket:'N' number:expected data:nil];
        }
        else
        {
            const BOOL isNew = packet.number == expected % 64;
            const BOOL isFirst = 'S' == packet.kind;
            if (isNew)
            {
                failures = 0;
                ++expected;
                if ('D' == packet.kind)
                    [contents appendData: Decode(packet.data)];
                if ('D' == packet.kind && progress && !progress([contents length]))
                {
                    [self sendPacket:'E' number:packet.number data:[@"Cancelled" dataUsingEncoding: NSASCIIStringEncoding]];
                    [self failWith:KermitErrorCancelled message:nil error:error];
                    return nil;
                }
            }
            else
                ++failures;
            if (isFirst)
                [self useParameters: packet.data];
            checkType = isFirst ? SHORT_CHECK : LONG_CHECK;
            [self sendPacket:'Y' number:packet.number data:(isFirst ? [self parameters] : nil)];
            checkType = LONG_CHECK;
            if (isNew && 'B' == packet.kind)
                return contents;
        }
        packet = [self readPacketWithTimeout: ANSWER_TIMEOUT];
    }
    [self failWith:KermitErrorNoAnswer message:nil error:error];
    return nil;
}

// Sends a request to the server and returns the first packet of its answer. A request is
// repeated only if the calculator asks for that, because it could be carried out twice.
- (KermitPacket *)request:(char)kind data:(NSData *)data error:(NSError **)error
{
    if (![self exchangeParametersWith:'I' error:error])
        return nil;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: COMMAND_TIMEOUT];
    [self sendPacket:kind number:0 data:data];
    while ([deadline timeIntervalSinceNow] > 0)
    {
        KermitPacket *answer = [self readPacketWithTimeout: [deadline timeIntervalSinceNow]];
        if (answer && 'N' == answer.kind)
            [self sendPacket:kind number:0 data:data];
        else if (answer && 'E' == answer.kind)
        {
            [self failWith:KermitErrorRefused message:Decode(answer.data) error:error];
            return nil;
        }
        else if (answer)
            return answer;
    }
    [self failWith:KermitErrorNoAnswer message:nil error:error];
    return nil;
}


#pragma mark Transactions

- (NSData *)runCommand:(NSData *)command error:(NSError **)error
{
    NSUInteger position = 0;
    NSData *encoded = Encode(command, &position, MAX_LENGTH - 2 - SHORT_CHECK);
    if (position < [command length])
    {
        [self failWith:KermitErrorRefused message:[@"The command is too long." dataUsingEncoding: NSASCIIStringEncoding] error:error];
        return nil;
    }
    KermitPacket *answer = [self request:'C' data:encoded error:error];
    if (answer && 'Y' == answer.kind)       // a short answer
        return Decode(answer.data);
    return answer ? [self receiveStartingWith:answer progress:nil error:error] : nil;
}

- (NSData *)fetchFile:(NSData *)name progress:(KermitProgress)progress error:(NSError **)error
{
    NSUInteger position = 0;
    KermitPacket *answer = [self request:'R' data:Encode(name, &position, MAX_LENGTH - 2 - SHORT_CHECK) error:error];
    return answer ? [self receiveStartingWith:answer progress:progress error:error] : nil;
}

- (BOOL)sendFile:(NSData *)contents name:(NSData *)name progress:(KermitProgress)progress error:(NSError **)error
{
    if (![self exchangeParametersWith:'S' error:error])
        return NO;
    checkType = LONG_CHECK;
    NSUInteger number = 1, position = 0, nameEnd = 0;
    const NSUInteger limit = maxLength - 2 - LONG_CHECK;
    if (![self deliver:'F' number:number++ data:Encode(name, &nameEnd, limit) error:error])
        return NO;
    while (position < [contents length])
    {
        if (![self deliver:'D' number:number++ data:Encode(contents, &position, limit) error:error])
            return NO;
        if (progress && !progress(position))
        {
            [self sendPacket:'E' number:number data:[@"Cancelled" dataUsingEncoding: NSASCIIStringEncoding]];
            return [self failWith:KermitErrorCancelled message:nil error:error];
        }
    }
    return [self deliver:'Z' number:number data:nil error:error] && [self deliver:'B' number:number + 1 data:nil error:error];
}

- (BOOL)finishWithError:(NSError **)error
{
    return [self exchangeParametersWith:'I' error:error]
        && nil != [self deliver:'G' number:0 data:[@"F" dataUsingEncoding: NSASCIIStringEncoding] error:error];
}
@end
