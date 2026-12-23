//
//  lowbat.m
//  emu48
//
//  The calculator warns if the battery of the Mac is low. Based on lowbat.c of
//  Emu48 1.68, Copyright (C) 2006 Christoph Gießelink.
//

#import "pch.h"
#import "EMU48.H"
#import <Foundation/Foundation.h>
#import <IOKit/ps/IOPowerSources.h>

NSTimeInterval batteryCheckInterval = 30;

// The setting "SimulateLowBattery" shows the warning without an empty battery.
static BOOL IsBatteryLow(void)
{
    @autoreleasepool
    {
        return kIOPSLowBatteryWarningNone != IOPSGetBatteryWarningLevel()
            || [[NSUserDefaults standardUserDefaults] boolForKey: @"SimulateLowBattery"];
    }
}

// The battery is never reported as very low: the calculator would switch itself
// off and stay off until the Mac is charged.
VOID GetBatteryState(BOOL *pbLBI, BOOL *pbVLBI)
{
    static BOOL bLow = NO;
    static NSTimeInterval checkedAt = -INFINITY;
    const NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
    if (now - checkedAt >= batteryCheckInterval)
    {
        bLow = IsBatteryLow();
        checkedAt = now;
    }
    *pbLBI = bLow;
    *pbVLBI = NO;
}
