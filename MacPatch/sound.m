//
//  sound.m
//  emu48
//
//  Based on sound.c of Emu48 1.68, Copyright (C) 2013 Christoph Gießelink.
//

#import "sound.h"
#import "pch.h"
#import "EMU48.H"
#import <AudioToolbox/AudioToolbox.h>
#import <pthread.h>

#define BUFFER_COUNT        3
#define BUFFER_SAMPLES      (SOUND_SAMPLE_RATE / 50)
#define IDLE_BUFFERS        50          // silent buffers until the output is released
#define AMPLITUDE           16000
#define MAX_WAITING_TIME    0.080       // the emulation waits if there is more to play
#define MIN_WAITING_TIME    0.060       // and goes on when this is left


#pragma mark - Audio output

@interface CalcAudioOutput ()
{
    AudioQueueRef    queue;
    dispatch_queue_t control;           // starts and pauses the audio queue, in order
    pthread_mutex_t  lock;              // for all below
    NSMutableData   *waiting;
    BOOL             playing;
    UINT             silentBuffers;
}
- (void)fillBuffer:(AudioQueueBufferRef)buffer;
@end

static void FillBuffer(void *output, AudioQueueRef queue, AudioQueueBufferRef buffer)
{
    [(CalcAudioOutput *)output fillBuffer: buffer];
    AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
}

@implementation CalcAudioOutput

- (id)init
{
    self = [super init];
    if (self)
    {
        AudioStreamBasicDescription format = {
            .mSampleRate = SOUND_SAMPLE_RATE, .mFormatID = kAudioFormatLinearPCM,
            .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            .mBytesPerPacket = sizeof(int16_t), .mFramesPerPacket = 1, .mBytesPerFrame = sizeof(int16_t),
            .mChannelsPerFrame = 1, .mBitsPerChannel = 8 * sizeof(int16_t)};
        int i;
        pthread_mutex_init(&lock, NULL);
        control = dispatch_queue_create("emu48.sound", DISPATCH_QUEUE_SERIAL);
        waiting = [[NSMutableData alloc] init];
        if (AudioQueueNewOutput(&format, FillBuffer, self, NULL, NULL, 0, &queue) != noErr)
        {
            [self release];
            return nil;
        }
        for (i = 0; i < BUFFER_COUNT; ++i)
        {
            AudioQueueBufferRef buffer;
            if (AudioQueueAllocateBuffer(queue, BUFFER_SAMPLES * sizeof(int16_t), &buffer) == noErr)
                FillBuffer(self, queue, buffer);
        }
    }
    return self;
}

- (void)dealloc
{
    pthread_mutex_lock(&lock);
    playing = NO;                       // a buffer filled now must not start a pause
    pthread_mutex_unlock(&lock);
    if (queue)
        AudioQueueDispose(queue, true);
    dispatch_release(control);
    pthread_mutex_destroy(&lock);
    [waiting release];
    [super dealloc];
}

- (void)fillBuffer:(AudioQueueBufferRef)buffer
{
    const NSUInteger size = buffer->mAudioDataBytesCapacity;
    BOOL idle;
    pthread_mutex_lock(&lock);
    const NSUInteger filled = [waiting length] < size ? [waiting length] : size;
    memcpy(buffer->mAudioData, [waiting bytes], filled);
    memset((char *)buffer->mAudioData + filled, 0, size - filled);
    [waiting replaceBytesInRange:NSMakeRange(0, filled) withBytes:NULL length:0];
    silentBuffers = filled ? 0 : silentBuffers + 1;
    idle = playing && silentBuffers == IDLE_BUFFERS;
    pthread_mutex_unlock(&lock);
    buffer->mAudioDataByteSize = (UInt32)size;
    if (idle)
        dispatch_async(control, ^{ [self pauseIfIdle]; });
}

- (void)pauseIfIdle
{
    pthread_mutex_lock(&lock);
    const BOOL idle = silentBuffers >= IDLE_BUFFERS && 0 == [waiting length];
    if (idle)
        playing = NO;
    pthread_mutex_unlock(&lock);
    if (idle)
        AudioQueuePause(queue);
}

- (void)playSamples:(const int16_t *)samples count:(NSUInteger)count
{
    pthread_mutex_lock(&lock);
    const BOOL start = !playing;
    [waiting appendBytes:samples length:count * sizeof(*samples)];
    playing = YES;
    if (start)
        silentBuffers = 0;
    pthread_mutex_unlock(&lock);
    if (start)
        dispatch_async(control, ^{ AudioQueueStart(self->queue, NULL); });
}

- (NSTimeInterval)waitingTime
{
    pthread_mutex_lock(&lock);
    const NSUInteger size = [waiting length];
    pthread_mutex_unlock(&lock);
    return (NSTimeInterval)size / sizeof(int16_t) / SOUND_SAMPLE_RATE;
}
@end


#pragma mark - Beeper

static id<CalcSoundOutput> gOutput = nil;
static double gLastInput = 0;           // for removing the constant part of the signal
static double gLastSample = 0;

void SetSoundOutput(id<CalcSoundOutput> output)
{
    [output retain];
    [gOutput release];
    gOutput = output;
}

// Appends samples of one beeper level. The constant part fades, so that a level
// kept between two tones does not click.
static VOID PlayLevel(BOOL bHigh, NSUInteger count)
{
    const double volume = fmax(0, fmin(1, [[NSUserDefaults standardUserDefaults] floatForKey: @"WaveVolume"]));
    const double input = (bHigh ? AMPLITUDE : -AMPLITUDE) * volume;
    int16_t samples[512];
    while (count > 0)
    {
        const NSUInteger part = count < ARRAYSIZEOF(samples) ? count : ARRAYSIZEOF(samples);
        NSUInteger i;
        for (i = 0; i < part; ++i)
        {
            gLastSample = input - gLastInput + 0.995 * gLastSample;
            gLastInput = input;
            samples[i] = (int16_t)fmax(INT16_MIN, fmin(INT16_MAX, gLastSample));
        }
        [gOutput playSamples:samples count:part];
        count -= part;
    }
}

// Emulation thread: keeps a program from running ahead of its sound, unless the
// thread is wanted elsewhere.
static VOID WaitForSound(VOID)
{
    if ([gOutput waitingTime] <= MAX_WAITING_TIME)
        return;
    while (!bInterrupt && [gOutput waitingTime] > MIN_WAITING_TIME)
        usleep(1000);
}

// The setting "system beep" replaces a tone by one alert sound.
static BOOL PlaysTones(VOID)
{
    return 1 == [[NSUserDefaults standardUserDefaults] integerForKey: @"WaveBeep"];
}

// The program changes the beeper line, bit 11 of the OUT register, to wOut.
VOID SoundOut(CHIPSET* w, WORD wOut)
{
    static DWORD dwLastCycles;          // at the previous change
    static QWORD qwRest;                // part of a sample left over, times dwCpuFreq
    // theoretical CPU frequency from given T2CYCLES
    const DWORD dwCpuFreq = T2CYCLES * 16384;
    const DWORD dwCycles = (DWORD)w->cycles - dwLastCycles;

    @autoreleasepool
    {
        if (dwCycles > dwCpuFreq / 2)   // first change of a tone
        {
            dwLastCycles = (DWORD)w->cycles;
            qwRest = 0;
            if (!PlaysTones())
                NSBeep();
            return;
        }

        // estimated CPU cycles for Clarke/Yorke chip
        const DWORD dwRealCycles = (cCurrentRomType == 'S') ? (dwCycles * 26) / 25 : (dwCycles * 11) / 10;
        w->cycles += dwRealCycles - dwCycles;
        dwLastCycles = (DWORD)w->cycles;

        if (PlaysTones())
        {
            qwRest += (QWORD)dwRealCycles * SOUND_SAMPLE_RATE;
            PlayLevel((w->out & 0x800) != 0, (NSUInteger)(qwRest / dwCpuFreq));
            qwRest %= dwCpuFreq;
            WaitForSound();
        }
    }
}

// Tone of the ROM patch for the beep routine: frequency in Hz, duration in ms.
VOID SoundBeep(DWORD dwFrequency, DWORD dwDuration)
{
    @autoreleasepool
    {
        if (!PlaysTones())
        {
            NSBeep();
            return;
        }
        const DWORD dwHalfPeriods = (DWORD)((QWORD)dwFrequency * dwDuration / 500);
        DWORD i;
        for (i = 0; i < dwHalfPeriods; ++i)
            PlayLevel(i & 1, SOUND_SAMPLE_RATE / 2 / dwFrequency);
        WaitForSound();
    }
}
