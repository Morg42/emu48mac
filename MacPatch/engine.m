//
//  engine.m
//  emu48
//
//  Created by Da Woon Jung on Thu Feb 26 2004.
//  Copyright (c) 2009 dwj. All rights reserved.
//  Modified in 2026, see README.md.
//

#import "pch.h"
#import "EMU48.H"
#import "engine.h"
#import "timer.h"

CRITICAL_SECTION csKeyLock;			// critical section for key scan
CRITICAL_SECTION csLcdLock;			// critical section for display update
CRITICAL_SECTION csIOLock;			// critical section for I/O access
CRITICAL_SECTION csT1Lock;			// critical section for timer1 access
CRITICAL_SECTION csT2Lock;			// critical section for timer2 access
//CRITICAL_SECTION csTxdLock;			// critical section for transmit byte
//CRITICAL_SECTION csRecvLock;		// critical section for receive byte
CRITICAL_SECTION csSlowLock;		// critical section for speed slow down
LARGE_INTEGER    lFreq;             // high performance counter frequency
LARGE_INTEGER    lAppStart;         // high performance counter value at Appl. start
HANDLE           hThread;
HANDLE           hEventShutdn;      // event handle to stop cpu thread
extern UINT    nState;
extern UINT    nNextState;


// Holding the emulated cpu: the main thread asks, the emulation thread stops at
// the next point between two instructions. Timers and clock are not touched.
static pthread_mutex_t gRestLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  gRestChanged = PTHREAD_COND_INITIALIZER;
static BOOL gHeld = NO;             // the main thread wants the cpu at rest
static BOOL gAtRest = NO;           // the emulation thread executes nothing

static VOID SetAtRest(BOOL atRest)
{
    pthread_mutex_lock(&gRestLock);
    while (!atRest && gHeld)
        pthread_cond_wait(&gRestChanged, &gRestLock);
    gAtRest = atRest;
    pthread_mutex_unlock(&gRestLock);
}

// Emulation thread: waits for an event and, if held, for ReleaseCpu().
VOID WaitAtRest(HANDLE hEvent)
{
    SetAtRest(YES);
    WaitForSingleObject(hEvent, INFINITE);
    SetAtRest(NO);
}

// Emulation thread: gives HoldCpu() the opportunity to stop it here.
VOID RestWhileHeld(VOID)
{
    SetAtRest(YES);
    SetAtRest(NO);
}

// Main thread: returns once the cpu stands still. The emulation thread may need
// the main thread to get there, so this keeps the run loop going.
VOID HoldCpu(VOID)
{
    BOOL atRest = NO;
    while (!atRest)
    {
        pthread_mutex_lock(&gRestLock);
        gHeld = YES;
        atRest = gAtRest;
        pthread_mutex_unlock(&gRestLock);
        if (!atRest)
        {
            bInterrupt = TRUE;      // leave the opcode loop
            Sleep(0);
        }
    }
}

VOID ReleaseCpu(VOID)
{
    pthread_mutex_lock(&gRestLock);
    gHeld = NO;
    pthread_cond_broadcast(&gRestChanged);
    pthread_mutex_unlock(&gRestLock);
}

@implementation CalcEngine

- (id) init
{
    self = [super init];
    if (self)
    {
        pthread_mutexattr_t ma;
        pthread_mutexattr_init(&ma);
#ifndef NDEBUG
        pthread_mutexattr_settype(&ma, PTHREAD_MUTEX_ERRORCHECK);
#endif
        pthread_mutex_init(&csKeyLock,  &ma);
        pthread_mutex_init(&csLcdLock,  &ma);
        pthread_mutex_init(&csIOLock,   &ma);
        pthread_mutex_init(&csT1Lock,   &ma);
        pthread_mutex_init(&csT2Lock,   &ma);
        pthread_mutex_init(&csSlowLock, &ma);
        pthread_mutexattr_destroy(&ma);
        hEventShutdn = CreateEvent(0,FALSE,FALSE,0);
        hEventDebug  = CreateEvent(0,FALSE,FALSE,0);
    }
    return self;
}

- (void) dealloc
{
    DestroyEvent(hEventDebug);
    DestroyEvent(hEventShutdn);
    pthread_mutex_destroy(&csSlowLock);
    pthread_mutex_destroy(&csT2Lock);
    pthread_mutex_destroy(&csT1Lock);
    pthread_mutex_destroy(&csIOLock);
    pthread_mutex_destroy(&csLcdLock);
    pthread_mutex_destroy(&csKeyLock);
    [super dealloc];
}

- (void) main
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    SetAtRest(NO);
    WorkerThread(nil);
    SetAtRest(YES);
//    if (pbyRom)
//    {
//        munmap(pbyRom, dwRomSize);
//        pbyRom = nil;
//    }
    [pool release];
}
@end
