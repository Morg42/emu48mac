//
//  remotecalc.h
//  emu48
//
//  A real HP 48GX in SERVER mode at a serial port.
//

#import "kermit.h"
#import "transferplace.h"

extern NSString * const RemoteCalculatorErrorDomain;
typedef enum {
    RemoteCalculatorErrorDamaged = 1,   // the copy differs from the original
    RemoteCalculatorErrorUnreadable,    // an answer that this side does not understand
    RemoteCalculatorErrorNoMemory,      // the calculator has not enough for the file
    RemoteCalculatorErrorNoDirectory    // the calculator is in the last directory that exists
} RemoteCalculatorErrorCode;

// Contents of a file as the calculator expects them: objects of the HP 48 and ASCII
// transfers stay as they are, other text becomes a string.
NSData *HpFileFromData(NSData *data);

// The text of a binary file that holds a string without control characters, or nil.
NSString *TextFromHpFile(NSData *file);

// Checksum of the object in a binary file, as BYTES returns it, for an object of the
// given number of nibbles.
uint16_t HpChecksum(const uint8_t *object, NSUInteger nibbles);

// Leaves the user's stack and flags as they were; call close at the end.
@interface RemoteCalculator : NSObject <TransferPlace>
{
    KermitClient   *client;
    NSArray        *path;
    NSInteger       ownDepth;           // of the user's stack, or -1 if not known yet
    NSInteger       depth;
    double          freeMemory;
}
- (id)initWithLink:(SerialLink *)link;
// Learns the current directory; the calculator must be in SERVER mode.
- (BOOL)connectWithError:(NSError **)error;
- (double)freeMemory;
// Removes what is left on the stack, and optionally ends the SERVER mode.
- (BOOL)closeAndFinishServer:(BOOL)finish error:(NSError **)error;
@end
