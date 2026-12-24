//
//  serverconnection.h
//  emu48
//
//  Connection to a real HP 48GX in SERVER mode.
//

#import "calcplace.h"
#import "kermit.h"

@interface ServerConnection : NSObject <CalculatorConnection>
{
    KermitClient   *client;
    NSInteger       userDepth;          // of the stack, or -1 if not known yet
    NSInteger       depth;
}
- (id)initWithLink:(SerialLink *)link;
// Closing ends the SERVER mode.
@end
