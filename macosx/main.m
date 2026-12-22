//
//  main.m
//  emu48mac
//
//  Created by Da Woon Jung on Wed Feb 18 2004.
//  Copyright (c) 2004 dwj. All rights reserved.
//  Modified in 2026, see README.md.
//


int main(int argc, const char *argv[])
{
    @autoreleasepool
    {
        // The app reopens its calculator itself; with window state to restore, AppKit may not ask it to.
        [[NSUserDefaults standardUserDefaults] registerDefaults: @{@"ApplePersistenceIgnoreState": @YES}];
    }
    return NSApplicationMain(argc, argv);
}
