//
//  emulatedconnection.h
//  emu48
//
//  Connection to the emulated calculator, without a cable. It runs commands as if the
//  user had typed them, and reads and writes objects on its stack.
//

#import "calcplace.h"

// Must not be used on the main thread, which it needs meanwhile.
@interface EmulatedConnection : NSObject <CalculatorConnection>
@end
