//
//  serial.h
//  emu48
//
//  Use of the emulated calculator's serial port by the Mac itself.
//

#import <Foundation/Foundation.h>

// Lets the emulated calculator release a device, and waits until it has. Until the device
// is returned, what the calculator sends to it goes into the void, as with a loose cable.
void BorrowSerialDevice(NSString *device);

// The emulated calculator opens the device again if its UART is still on.
void ReturnSerialDevice(void);
