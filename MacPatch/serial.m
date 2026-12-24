//
//  serial.m
//  emu48
//
//  Created by Da Woon Jung on 2009-01-21
//  Copyright 2009 Da Woon Jung. All rights reserved.
//  Modified in 2026, see README.md.
//
//  The UART of the calculator on a serial port of the Mac. Based on serial.c of
//  Emu48 1.68, Copyright (C) 1998 Christoph Gießelink. The port is the device in
//  the setting "SerialPort"; without one the calculator sends into the void.
//

#import "pch.h"
#import "EMU48.H"
#import "IO.H"
#import "serial.h"
#import "seriallink.h"
#import <Foundation/Foundation.h>
#import <fcntl.h>
#import <poll.h>
#import <pthread.h>
#import <sys/ioctl.h>

#define INTERRUPT ((void)(Chipset.SoftInt=TRUE,bInterrupt=TRUE))

// state of USRQ
#define NINT2ERBZ ((Chipset.IORam[IOC] & (SON | ERBZ)) == (SON | ERBZ) && (Chipset.IORam[RCS] & RBZ) != 0)
#define	NINT2ERBF ((Chipset.IORam[IOC] & (SON | ERBF)) == (SON | ERBF) && (Chipset.IORam[RCS] & RBF) != 0)
#define NINT2ETBE ((Chipset.IORam[IOC] & (SON | ETBE)) == (SON | ETBE) && (Chipset.IORam[TCS] & TBF) == 0)

#define NINT2USRQ (NINT2ERBZ || NINT2ERBF || NINT2ETBE)

#define BITS_PER_BYTE   11              // start bit, 8 data bits and 2 stop bits
#define SEND_AHEAD      0.002           // seconds that the Mac may be behind the calculator
#define CLOSE_DELAY     0.025           // for the last byte, as a real calculator needs
#define REOPEN_INTERVAL 0.5             // seconds between attempts to find a lost port again

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;   // for all below
static int       gPort = -1;
static int       gWakeUp[2] = {-1, -1}; // a pipe that ends a wait of the thread
static pthread_t gThread;
static BOOL      gRunning = NO;
static BOOL      gSending = NO;         // gByte is still to be sent
static BYTE      gByte;
static double    gSentUntil = 0;        // when the line gets idle
static BYTE      gReceived[4096];       // ring buffer
static UINT      gReadAt = 0;
static UINT      gCount = 0;
static NSString *gHeldDevice = nil;     // what gPort is open for
static NSString *gLentDevice = nil;     // what the Mac uses itself
static pthread_cond_t gReleased = PTHREAD_COND_INITIALIZER;     // gHeldDevice became nil

static double Now(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

static UINT BaudRate(void)
{
    static const UINT rates[] = { 1200, 1920, 2400, 3840, 4800, 7680, 9600, 15360 };
    return rates[Chipset.IORam[BAUD] & 0x7];
}

static void WakeUpThread(void)
{
    const BYTE byte = 0;
    write(gWakeUp[1], &byte, 1);
}

// Lets a sleeping calculator handle an interrupt request.
static void WakeUpCalculator(void)
{
    if (Chipset.SoftInt && Chipset.Shutdn)
    {
        Chipset.bShutdnWake = TRUE;
        SetEvent(hEventShutdn);
    }
}

static void AddReceived(const BYTE *bytes, UINT count)
{
    UINT i;
    pthread_mutex_lock(&gLock);
    for (i = 0; i < count && gCount < ARRAYSIZEOF(gReceived); ++i)
        gReceived[(gReadAt + gCount++) % ARRAYSIZEOF(gReceived)] = bytes[i];
    pthread_mutex_unlock(&gLock);
}

// Opens the chosen port; gLock must be held. Returns -1 without one or while the Mac uses
// it, and with errno set if it cannot be opened.
static int OpenPort(void)
{
    int port = -1;
    @autoreleasepool
    {
        NSString *device = [[NSUserDefaults standardUserDefaults] stringForKey: @"SerialPort"];
        errno = 0;
        if ([device length] > 0 && ![device isEqualToString: gLentDevice])
            port = OpenSerialDevice(device, BaudRate());	// parity is emulated by software
        if (-1 != port)
        {
            [gHeldDevice release];
            gHeldDevice = [device copy];
        }
    }
    return port;
}

// Puts the port in the place of the lost one once it is there again, for example plugged in.
static BOOL ReopenPort(void)
{
    pthread_mutex_lock(&gLock);
    const int port = OpenPort();
    if (-1 != port)
    {
        dup2(port, gPort);					// other threads go on using gPort
        close(port);
    }
    pthread_mutex_unlock(&gLock);
    return -1 != port;
}

// Tells BorrowSerialDevice() that the port is closed; gLock must be held.
static void NoteReleased(void)
{
    [gHeldDevice release];
    gHeldDevice = nil;
    pthread_cond_broadcast(&gReleased);
}

// Closes the port but keeps gPort valid for other threads; gLock must be held.
static void ReleasePort(void)
{
    const int nowhere = open("/dev/null", O_RDWR);
    dup2(nowhere, gPort);
    close(nowhere);
    NoteReleased();
}

void BorrowSerialDevice(NSString *device)
{
    pthread_mutex_lock(&gLock);
    [gLentDevice release];
    gLentDevice = [device copy];
    if ([gHeldDevice isEqualToString: device])
        WakeUpThread();
    while ([gHeldDevice isEqualToString: device])
        pthread_cond_wait(&gReleased, &gLock);
    pthread_mutex_unlock(&gLock);
}

void ReturnSerialDevice(void)
{
    pthread_mutex_lock(&gLock);
    [gLentDevice release];
    gLentDevice = nil;
    pthread_mutex_unlock(&gLock);
}

// Whether the last read or write failed because the port is gone, for example unplugged.
static BOOL IsPortLost(void)
{
    return EAGAIN != errno && EINTR != errno;
}

// Sends and receives while the port is open. While it is lost, bytes are sent into the void.
static void *SerialThread(void *unused)
{
    BOOL lost = NO;
    double reopenAt = 0;
    pthread_setname_np("emu48.serial");
    pthread_mutex_lock(&gLock);
    while (gRunning)
    {
        if (gHeldDevice && [gHeldDevice isEqualToString: gLentDevice])
        {
            ReleasePort();
            lost = YES;
        }
        const double wait = gSending ? gSentUntil - SEND_AHEAD - Now() : lost ? REOPEN_INTERVAL : 1;
        if (gSending && wait <= 0)
        {
            const double start = fmax(Now(), gSentUntil);
            const BOOL sent = lost || 1 == write(gPort, &gByte, 1);
            lost = lost || (!sent && IsPortLost());
            if (sent || lost)
            {
                gSentUntil = start + (double)BITS_PER_BYTE / BaudRate();
                gSending = NO;
                pthread_mutex_unlock(&gLock);
                IOBit(TCS,TBZ,FALSE);		// clear transmitter busy bit
                CommTransmit();				// check for new char to transmit
                WakeUpCalculator();
                pthread_mutex_lock(&gLock);
                continue;
            }
        }

        struct pollfd events[] = {{gWakeUp[0], POLLIN, 0}, {gPort, gCount < ARRAYSIZEOF(gReceived) ? POLLIN : 0, 0}};
        pthread_mutex_unlock(&gLock);
        poll(events, lost ? 1 : 2, (int)fmax(1, wait * 1000));

        BYTE bytes[256];
        if (events[0].revents & POLLIN)
            read(gWakeUp[0], bytes, sizeof(bytes));
        if (events[1].revents & POLLIN)
        {
            const ssize_t count = read(gPort, bytes, sizeof(bytes));
            lost = 0 == count || (count < 0 && IsPortLost());
            if (count > 0)
            {
                AddReceived(bytes, (UINT)count);
                CommReceive();
                WakeUpCalculator();
            }
        }
        else if (events[1].revents & (POLLHUP | POLLERR | POLLNVAL))
            lost = YES;
        if (lost && Now() >= reopenAt)
        {
            lost = !ReopenPort();
            reopenAt = Now() + REOPEN_INTERVAL;
        }
        pthread_mutex_lock(&gLock);
    }
    pthread_mutex_unlock(&gLock);
    return NULL;
}

BOOL CommOpen(LPTSTR strWirePort,LPTSTR strIrPort)
{
    CommClose();
    if (Chipset.IORam[IR_CTRL] & EIRU)		// the infrared line is not connected
        return NO;

    pthread_mutex_lock(&gLock);
    gPort = OpenPort();
    if (-1 == gPort)
    {
        if (0 != errno)
            NSLog(@"Cannot open the serial port: %s", strerror(errno));
        pthread_mutex_unlock(&gLock);
        return NO;
    }
    pipe(gWakeUp);
    fcntl(gWakeUp[0], F_SETFL, O_NONBLOCK);
    pthread_mutex_unlock(&gLock);
    gReadAt = gCount = 0;
    gSending = NO;
    gSentUntil = 0;
    CommTxBRK();							// update BRK condition
    gRunning = YES;
    pthread_create(&gThread, NULL, SerialThread, NULL);
    return YES;
}

VOID CommClose(VOID)
{
    double wait;
    if (-1 == gPort)
        return;

    do										// send the last byte
    {
        pthread_mutex_lock(&gLock);
        wait = gSending ? CLOSE_DELAY : gSentUntil + CLOSE_DELAY - Now();
        pthread_mutex_unlock(&gLock);
        if (wait > 0)
            usleep((useconds_t)(fmin(wait, CLOSE_DELAY) * 1e6));
    }
    while (wait > 0);

    pthread_mutex_lock(&gLock);
    gRunning = NO;
    pthread_mutex_unlock(&gLock);
    WakeUpThread();
    pthread_join(gThread, NULL);
    pthread_mutex_lock(&gLock);
    close(gPort);
    close(gWakeUp[0]);
    close(gWakeUp[1]);
    gPort = gWakeUp[0] = gWakeUp[1] = -1;
    NoteReleased();
    pthread_mutex_unlock(&gLock);
}

VOID CommSetBaud(VOID)
{
    if (-1 != gPort)
        SetSerialBaudRate(gPort, BaudRate());
}

BOOL UpdateUSRQ(VOID)						// USRQ handling
{
	BOOL bUSRQ = NINT2USRQ;
	IOBit(SRQ1,USRQ,bUSRQ);					// update USRQ bit
	return bUSRQ;
}

VOID CommTxBRK(VOID)
{
    const BOOL bBreak = 0 != (Chipset.IORam[TCS] & BRK);
    if (-1 != gPort)
        ioctl(gPort, bBreak ? TIOCSBRK : TIOCCBRK);
    if (bBreak && (Chipset.IORam[TCS] & LPB))	// is loopback bit set
    {
        const BYTE byte = 0;
        pthread_mutex_lock(&gLock);
        gCount = 0;							// clear receive buffer
        pthread_mutex_unlock(&gLock);
        AddReceived(&byte, 1);
        CommReceive();						// receive available byte
        IOBit(RCS,RER,TRUE);				// receiver error (no stop bit)
    }
}

VOID CommTransmit(VOID)
{
    BOOL bLoopback = FALSE;
    BYTE byte = 0;
    pthread_mutex_lock(&gLock);
    if (   (Chipset.IORam[TCS] & TBZ) == 0	// transmitter not busy
        && (Chipset.IORam[TCS] & TBF) != 0)	// transmit buffer full
    {
        byte = (Chipset.IORam[TBR_MSB] << 4) | Chipset.IORam[TBR_LSB];
        IOBit(TCS,TBF,FALSE);				// clear transmit buffer full bit
        bLoopback = 0 != (Chipset.IORam[TCS] & LPB);
        if (-1 != gPort)
        {
            IOBit(TCS,TBZ,TRUE);			// set transmitter busy bit
            gByte = byte;
            gSending = YES;
            WakeUpThread();
        }
    }
    pthread_mutex_unlock(&gLock);
    if (bLoopback)
    {
        AddReceived(&byte, 1);
        CommReceive();						// receive available byte
    }
    if (UpdateUSRQ())						// update USRQ bit
        INTERRUPT;
}

VOID CommReceive(VOID)
{
    BOOL bReceived = FALSE;
    pthread_mutex_lock(&gLock);
    if (!(Chipset.IORam[IOC] & SON))		// UART off
        gCount = 0;
    else if ((Chipset.IORam[RCS] & RBF) == 0 && gCount > 0)	// receive buffer empty
    {
        const BYTE byte = gReceived[gReadAt];
        gReadAt = (gReadAt + 1) % ARRAYSIZEOF(gReceived);
        --gCount;
        Chipset.IORam[RBR_MSB] = byte >> 4;
        Chipset.IORam[RBR_LSB] = byte & 0x0f;
        IOBit(RCS,RBF,TRUE);				// receive buffer full
        bReceived = TRUE;
    }
    pthread_mutex_unlock(&gLock);
    if (bReceived && UpdateUSRQ())			// update USRQ bit
        INTERRUPT;
}
