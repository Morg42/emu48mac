//
//  seriallink.h
//  emu48
//
//  Access to a serial port of the Mac, as raw bytes.
//

#import <Foundation/Foundation.h>

// Opens a device for this process alone: 8 data bits, 2 stop bits, no parity and no
// flow control. Returns -1 and sets errno if that fails.
int OpenSerialDevice(NSString *device, uint32_t baudRate);
void SetSerialBaudRate(int port, uint32_t baudRate);

// Bytes to and from what is connected; for one thread at a time.
@interface SerialLink : NSObject
{
    int             port;
    uint8_t         buffer[1024];
    NSUInteger      position;
    NSUInteger      count;
}
// Returns nil if the device cannot be opened, for example while the emulated calculator uses it.
- (id)initWithDevice:(NSString *)device baudRate:(uint32_t)baudRate error:(NSError **)error;

// The next byte, or -1 if none arrives in time.
- (int)readByteWithTimeout:(NSTimeInterval)seconds;
- (BOOL)write:(NSData *)data;
- (void)discardInput;
@end
