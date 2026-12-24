//
//  kermit.h
//  emu48
//
//  The Mac's side of a Kermit transfer with an HP 48 in SERVER mode.
//

#import "seriallink.h"

extern NSString * const KermitErrorDomain;
typedef enum {
    KermitErrorNoAnswer = 1,            // nothing connected, or not in SERVER mode
    KermitErrorRefused,                 // the description is the calculator's message
    KermitErrorCancelled
} KermitErrorCode;

// Gets the number of bytes of the file that are done; returns NO to cancel.
typedef BOOL (^KermitProgress)(NSUInteger bytes);

// All methods wait for the calculator, so they belong on a background thread.
@interface KermitClient : NSObject
{
    SerialLink     *link;
    int             checkType;          // characters of the checksum
    NSUInteger      maxLength;          // of a packet, as the calculator wants it
}
- (id)initWithLink:(SerialLink *)link;

// Runs a command line in the calculator's character set. Returns the stack as the
// calculator displays it after the command. A command must fit into one packet.
- (NSData *)runCommand:(NSData *)command error:(NSError **)error;

- (BOOL)sendFile:(NSData *)contents name:(NSData *)name progress:(KermitProgress)progress error:(NSError **)error;
- (NSData *)fetchFile:(NSData *)name progress:(KermitProgress)progress error:(NSError **)error;

// Ends the SERVER mode.
- (BOOL)finishWithError:(NSError **)error;
@end
