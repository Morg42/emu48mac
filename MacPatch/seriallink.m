//
//  seriallink.m
//  emu48
//

#import "seriallink.h"
#import <IOKit/serial/ioss.h>
#import <fcntl.h>
#import <poll.h>
#import <sys/ioctl.h>
#import <termios.h>

#define WRITE_TIMEOUT   2000            // milliseconds without any progress

void SetSerialBaudRate(int port, uint32_t baudRate)
{
    struct termios settings;
    speed_t speed = baudRate;
    if (0 != tcgetattr(port, &settings))
        return;
    cfmakeraw(&settings);
    settings.c_cflag |= CLOCAL | CREAD | CSTOPB;
    settings.c_cflag &= ~CRTSCTS;
    cfsetspeed(&settings, B9600);
    tcsetattr(port, TCSANOW, &settings);
    ioctl(port, IOSSIOSPEED, &speed);       // any rate, unlike cfsetspeed()
}

int OpenSerialDevice(NSString *device, uint32_t baudRate)
{
    const int port = open([device fileSystemRepresentation], O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (-1 != port)
    {
        ioctl(port, TIOCEXCL);
        SetSerialBaudRate(port, baudRate);
        tcflush(port, TCIOFLUSH);
    }
    return port;
}


@implementation SerialLink

- (id)initWithDevice:(NSString *)device baudRate:(uint32_t)baudRate error:(NSError **)error
{
    self = [super init];
    if (self)
    {
        port = OpenSerialDevice(device, baudRate);
        if (-1 == port)
        {
            if (error)
                *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            [self release];
            return nil;
        }
    }
    return self;
}

- (void)dealloc
{
    if (-1 != port)
        close(port);
    [super dealloc];
}

- (int)readByteWithTimeout:(NSTimeInterval)seconds
{
    if (position == count)
    {
        struct pollfd event = {port, POLLIN, 0};
        position = count = 0;
        if (poll(&event, 1, (int)(seconds * 1000)) <= 0)
            return -1;
        const ssize_t received = read(port, buffer, sizeof(buffer));
        if (received <= 0)
            return -1;
        count = received;
    }
    return buffer[position++];
}

- (BOOL)write:(NSData *)data
{
    const uint8_t *bytes = [data bytes];
    NSUInteger left = [data length];
    while (left > 0)
    {
        struct pollfd event = {port, POLLOUT, 0};
        if (poll(&event, 1, WRITE_TIMEOUT) <= 0)
            return NO;
        const ssize_t written = write(port, bytes, left);
        if (written < 0 && EAGAIN != errno)
            return NO;
        if (written > 0)
        {
            bytes += written;
            left -= written;
        }
    }
    return YES;
}

- (void)discardInput
{
    position = count = 0;
    tcflush(port, TCIFLUSH);
}
@end
