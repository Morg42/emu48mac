//
//  calcplace.h
//  emu48
//
//  The directories of an HP 48GX, real or emulated, as a place for transfers.
//

#import "transferplace.h"

#define BINARY_HEADER       "HPHP48-"
#define BINARY_HEADER_SIZE  8           // with the letter of the ROM version
#define TEXT_HEADER         "%%HP:"

extern NSString * const CalculatorErrorDomain;
typedef enum {
    CalculatorErrorRefused = 1,         // the description is the calculator's message
    CalculatorErrorDamaged,             // the copy differs from the original
    CalculatorErrorUnreadable,          // something that this side does not understand
    CalculatorErrorNoMemory,            // the calculator has not enough for the file
    CalculatorErrorNoDirectory,         // the calculator is in the last directory that exists
    CalculatorErrorBusy                 // the emulated calculator is off, stopped or busy
} CalculatorErrorCode;

BOOL HasPrefix(NSData *data, const char *prefix);

// Contents of a file as the calculator expects them: objects of the HP 48 and ASCII
// transfers stay as they are, other text becomes a string.
NSData *HpFileFromData(NSData *data);

// The text of a binary file that holds a string without control characters, or nil.
NSString *TextFromHpFile(NSData *file);

// Checksum of the object in a binary file, as BYTES returns it, for an object of the
// given number of nibbles.
uint16_t HpChecksum(const uint8_t *object, NSUInteger nibbles);

// A way to run commands in a calculator and to exchange files with it. The user's stack
// and flags stay as they were.
@protocol CalculatorConnection <NSObject>
// What a command line leaves on the stack, level 1 first, as the calculator shows it:
// strings in quotes and names in apostrophes. Other objects than these and real numbers
// may be shown differently. A level may be cut after 78 characters, so a command has to put
// the parts of a long result on levels of their own. Returns nil if the command failed.
- (NSArray<NSString *> *)resultsOfCommand:(NSString *)command error:(NSError **)error;

// Stores a file for the calculator, see HpFileFromData(), and replaces a variable.
- (BOOL)sendFile:(NSData *)file name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error;
- (NSData *)fetchFile:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error;
- (void)close;
@end

@interface CalculatorPlace : NSObject <TransferPlace>
{
    id<CalculatorConnection> connection;
    NSArray        *path;
    double          freeMemory;
}
- (id)initWithConnection:(id<CalculatorConnection>)connection;
// Learns the current directory.
- (BOOL)connectWithError:(NSError **)error;
- (double)freeMemory;
- (void)disconnect;
@end
