//
//  sound.h
//  emu48
//
//  Sound of the calculator's beeper, a line that programs switch on and off.
//  Based on sound.c of Emu48 1.68, Copyright (C) 2013 Christoph Gießelink.
//

#import <Foundation/Foundation.h>

#define SOUND_SAMPLE_RATE 44100

// Where the sound goes.
@protocol CalcSoundOutput <NSObject>
// Plays mono samples after those still waiting. Called on the emulation thread.
- (void)playSamples:(const int16_t *)samples count:(NSUInteger)count;
// Time that the waiting samples take.
- (NSTimeInterval)waitingTime;
@end

// Plays through the Mac's default sound output, which is only in use meanwhile.
@interface CalcAudioOutput : NSObject <CalcSoundOutput>
@end

// Selects the output, nil for none. The emulation thread must not run.
void SetSoundOutput(id<CalcSoundOutput> output);
