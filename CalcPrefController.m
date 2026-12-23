//
//  CalcPrefController.m
//  emu48
//
//  Created by Da-Woon Jung on Thu Feb 19 2004.
//  Copyright (c) 2004 dwj. All rights reserved.
//  Modified in 2026, see README.md.
//
#import "CalcPrefController.h"
#import "pch.h"
#import "EMU48.H"
#import "IO.H"
#import "files.h"
#import "kmlparser.h"
#import "CalcBackend.h"
#import "CalcView.h"
#import <objc/message.h>
#if __IPHONE_OS_VERSION_MIN_REQUIRED >= 30000
#import <MobileCoreServices/MobileCoreServices.h>
#endif

@interface CalcPrefController(Private)
- (void)refreshPort1WithPluggedStatus:(BOOL)isPlugged writeable:(BOOL)isWriteable;
- (void)refreshPort2WithFilename:(NSString *)aFilename;
//- (void)refreshCalculators:(id)aArg;
@end


// Error code in the app's own domain.
enum { kCalcErrorMissingRom = -2 };

// Handles the button "Show Folder" of the alert about a missing ROM.
@interface CalcFolderOpener : NSObject
@end

@implementation CalcFolderOpener
- (BOOL)attemptRecoveryFromError:(NSError *)error optionIndex:(NSUInteger)index
{
    if (1 == index)
        [[NSWorkspace sharedWorkspace] openURL: [NSURL fileURLWithPath:[CalcPrefController userCalculatorsPath] isDirectory:YES]];
    return NO;
}

- (void)attemptRecoveryFromError:(NSError *)error optionIndex:(NSUInteger)index delegate:(id)delegate didRecoverSelector:(SEL)selector contextInfo:(void *)contextInfo
{
    BOOL recovered = [self attemptRecoveryFromError:error optionIndex:index];
    if (delegate)
        ((void (*)(id, SEL, BOOL, void *))objc_msgSend)(delegate, selector, recovered, contextInfo);
}
@end


@implementation CalcPrefController

- (id)init
{
    self = [super init];
    if (self)
    {
        calculators = [[NSMutableArray alloc] init];
        standardCalcs = [[[self class] calculatorsAtPath:CALC_RES_PATH relativeToPath:[[NSBundle mainBundle] resourcePath]] retain];
        if (standardCalcs)
        {
            NSEnumerator *standardCalcEnum = [standardCalcs objectEnumerator];
            NSNumber *readonly = [[NSNumber alloc] initWithBool: YES];
            id standardCalc;
            while ((standardCalc = [standardCalcEnum nextObject]))
                [standardCalc setObject:readonly forKey:@"readonly"];
            [readonly release];
//            [self setCalculators: standardCalcs];
        }
        [self refreshCalculators: nil];
    }
    return self;
}

- (void)dealloc
{
    [calculators release];
    [standardCalcs release];
    [super dealloc];
}

+ (void)registerDefaults
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults registerDefaults: [CalcPrefController cleanDefaults]];
}

+ (NSDictionary *)cleanDefaults
{
    NSString *errorDesc = nil;
    NSPropertyListFormat format;
    NSString *plistPath = [[NSBundle mainBundle] pathForResource:@"defaults" ofType:@"plist"];
    NSData *plistData = [[NSFileManager defaultManager] contentsAtPath:plistPath];
    NSDictionary *defaults = (NSDictionary *)[NSPropertyListSerialization propertyListFromData:plistData mutabilityOption:NSPropertyListImmutable format:&format errorDescription:&errorDesc];
    return defaults;
}

+ (void)resetDefaults
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *cleanDefaults = [CalcPrefController cleanDefaults];
    NSEnumerator *keyEnum = [cleanDefaults keyEnumerator];
    NSString *key;
    while ((key = [keyEnum nextObject]))
    {
        [defaults setObject:[cleanDefaults objectForKey:key] forKey:key];
    }
}

/*
+ (NSDictionary *)volatileDefaults
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO],  @"Port1Plugged",
            [NSNumber numberWithBool:NO],  @"Port1Writeable",
            [NSNumber numberWithBool:NO],  @"Port1Enabled",
            [NSNumber numberWithBool:NO],  @"Port2Enabled",
            nil];
}
*/

- (int)DefaultCalculator
{
    return defaultCalculator;
}

- (void)setDefaultCalculator:(int)aIndex
{
    NSArray *allCalcs = [self calculators];
    int count = (int)[allCalcs count];
    NSDictionary *calc;
    if (aIndex < count)
    {
        defaultCalculator = aIndex;
        calc = [allCalcs objectAtIndex: aIndex];
        [[NSUserDefaults standardUserDefaults] setObject:[calc objectForKey: @"path"] forKey: @"DefaultCalculator"];
    }
    else
    {
        defaultCalculator = 0;
        [[NSUserDefaults standardUserDefaults] removeObjectForKey: @"DefaultCalculator"];
    }
}

#define USERDEFAULTS_ACCESSOR_BOOL(n)  -(BOOL)n{return [[NSUserDefaults standardUserDefaults] boolForKey:@#n];} \
    -(void)set##n:(BOOL)value{[[NSUserDefaults standardUserDefaults] setBool:value forKey:@#n];}

#define USERDEFAULTS_ACCESSOR_INT(n)   -(int)n{return (int)[[NSUserDefaults standardUserDefaults] integerForKey:@#n];} \
    -(void)set##n:(int)value{[[NSUserDefaults standardUserDefaults] setInteger:value forKey:@#n];}

USERDEFAULTS_ACCESSOR_BOOL(ReloadFiles)

-(BOOL)RealSpeed
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"RealSpeed"];
}
-(void)setRealSpeed:(BOOL)value
{
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"RealSpeed"];
    SetSpeed(value);
}

-(BOOL)Grayscale
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"Grayscale"];
}
-(void)setGrayscale:(BOOL)value
{
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"Grayscale"];
    CalcView * calcView = [[CalcBackend sharedBackend] calcView];
    UINT nOldState = SwitchToState(SM_INVALID);
    [calcView setLcdGrayscaleMode: value];
#if TARGET_OS_IPHONE
    [calcView setNeedsDisplay];
#else
    [calcView setNeedsDisplay: YES];
#endif
    SwitchToState(nOldState);
}

-(BOOL)AlwaysOnTop
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"AlwaysOnTop"];
}
-(void)setAlwaysOnTop:(BOOL)value
{
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"AlwaysOnTop"];
    CalcBackend * backend = [CalcBackend sharedBackend];
    if(backend && [backend calcView]) {
        if(value)
            [[[backend calcView] window] setLevel:NSFloatingWindowLevel];
        else
            [[[backend calcView] window] setLevel:NSNormalWindowLevel];
    }
}

USERDEFAULTS_ACCESSOR_BOOL(AutoSaveOnExit)
USERDEFAULTS_ACCESSOR_BOOL(LoadObjectWarning)
USERDEFAULTS_ACCESSOR_BOOL(AlwaysDisplayLog)
USERDEFAULTS_ACCESSOR_BOOL(RomWriteable)
USERDEFAULTS_ACCESSOR_INT(Mnemonics)
USERDEFAULTS_ACCESSOR_INT(WaveBeep)

- (float)WaveVolume { return [[NSUserDefaults standardUserDefaults] floatForKey: @"WaveVolume"]; }
- (void)setWaveVolume:(float)value { [[NSUserDefaults standardUserDefaults] setFloat:value forKey:@"WaveVolume"]; }

- (BOOL)Port1Plugged
{
    if (cCurrentRomType=='S' || cCurrentRomType=='G' || cCurrentRomType==0)
    {
        return ((Chipset.cards_status & PORT1_PRESENT) != 0);
    }
    return NO;
}
- (void)setPort1Plugged:(BOOL)value
{
    [self refreshPort1WithPluggedStatus:value writeable:[self Port1Writeable]];
}

- (BOOL)Port1Writeable
{
    if (cCurrentRomType=='S' || cCurrentRomType=='G' || cCurrentRomType==0)
    {
        return ((Chipset.cards_status & PORT1_WRITE) != 0);
    }
    return NO;
}
- (void)setPort1Writeable:(BOOL)value
{
    [self refreshPort1WithPluggedStatus:[self Port1Plugged] writeable:value];
}

- (BOOL)Port1Enabled
{
    if (cCurrentRomType=='S' || cCurrentRomType=='G' || cCurrentRomType==0)
    {
        if (nState != SM_INVALID)        // Invalid State
            return YES;
    }
    return NO;
}
- (void)setPort1Enabled:(BOOL)value
{
}

//- (void)refreshPort1WithPlugged:(BOOL)isPlugged writeable:(BOOL)isWriteable
- (void)refreshPort1WithPluggedStatus:(BOOL)isPlugged writeable:(BOOL)isWriteable
{
    if (Chipset.Port1Size && (cCurrentRomType!='X' || cCurrentRomType!='2' || cCurrentRomType!='Q'))   // CdB for HP: add apples
    {
        UINT nOldState = SwitchToState(SM_SLEEP);
        // save old card status
        BYTE bCardsStatus = Chipset.cards_status;
        
        // port1 disabled?
        Chipset.cards_status &= ~(PORT1_PRESENT | PORT1_WRITE);
        if (isPlugged)
        {
            Chipset.cards_status |= PORT1_PRESENT;
            if (isWriteable)
                Chipset.cards_status |= PORT1_WRITE;
        }
        
        // changed card status in slot1?
        if (   ((bCardsStatus ^ Chipset.cards_status) & (PORT1_PRESENT | PORT1_WRITE)) != 0
            && (Chipset.IORam[CARDCTL] & ECDT) != 0 && (Chipset.IORam[TIMER2_CTRL] & RUN) != 0
            )
        {
            Chipset.HST |= MP;            // set Module Pulled
            IOBit(SRQ2,NINT,FALSE);        // set NINT to low
            Chipset.SoftInt = TRUE;        // set interrupt
            bInterrupt = TRUE;
        }
        SwitchToState(nOldState);
    }
}


- (BOOL)Port2IsShared
{
    return [[NSUserDefaults standardUserDefaults] boolForKey: @"Port2IsShared"];
}
- (void)setPort2IsShared:(BOOL)value
{
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"Port2IsShared"];
    [self refreshPort2WithFilename: [self Port2Filename]];
}

- (BOOL)Port2Writeable
{
//    if (cCurrentRomType=='S' || cCurrentRomType=='G' || cCurrentRomType==0)
//    {
//        return ((Chipset.cards_status & PORT2_WRITE) != 0);
//    }
//    return NO;
    return [[NSUserDefaults standardUserDefaults] boolForKey: @"Port2Writeable"];
}
- (void)setPort2Writeable:(BOOL)value
{
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:@"Port2Writeable"];
    [self refreshPort2WithFilename:[self Port2Filename]];
}

- (NSString *)Port2Filename
{
    if (0 == [[[NSUserDefaults standardUserDefaults] stringForKey: @"Port2Filename"] length]
        && nil == [[NSUserDefaults standardUserDefaults] dataForKey: @"Port2Filename"])
        return nil;
    return [[[NSUserDefaults standardUserDefaults] URLForKey: @"Port2Filename"] path];
}
// Path of the card in port 2; without one the card is removed.
- (void)setPort2Filename:(NSString *)value
{
    if ([value length] > 0)
        [[NSUserDefaults standardUserDefaults] setURL:[NSURL fileURLWithPath: value] forKey:@"Port2Filename"];
    else
        [[NSUserDefaults standardUserDefaults] removeObjectForKey: @"Port2Filename"];
    [self refreshPort2WithFilename: value];
}

- (BOOL)Port2Enabled
{
    if (cCurrentRomType=='S' || cCurrentRomType=='G' || cCurrentRomType==0)
    {
        return YES;
    }
    return NO;
}
- (void)setPort2Enabled:(BOOL)value
{
}

- (void)refreshPort2WithFilename:(NSString *)aFilename
{
    // The card is attached when a calculator is opened.
    if (![[CalcBackend sharedBackend] isRunning])
        return;

    UINT nOldState = SwitchToState(SM_INVALID);
    
    UnmapPort2();				// unmap port2

    if (cCurrentRomType)		// ROM defined
    {
        if ([aFilename length] > 0)
            MapPort2([aFilename UTF8String]);

        // port2 changed and card detection enabled
        if (   (Chipset.wPort2Crc != wPort2Crc)
            && (Chipset.IORam[CARDCTL] & ECDT) != 0 && (Chipset.IORam[TIMER2_CTRL] & RUN) != 0
            )
        {
            Chipset.HST |= MP;		// set Module Pulled
            IOBit(SRQ2,NINT,FALSE);	// set NINT to low
            Chipset.SoftInt = TRUE;	// set interrupt
            bInterrupt = TRUE;
        }
        // save fingerprint of port2
        Chipset.wPort2Crc = wPort2Crc;
    }
    SwitchToState(nOldState);
}

// Folder for the user's own skins and ROMs.
+ (NSString *)userCalculatorsPath
{
    NSArray *systemPaths = NSSearchPathForDirectoriesInDomains(
#if TARGET_OS_IPHONE
        NSDocumentDirectory,
#else
        NSApplicationSupportDirectory,
#endif
        NSUserDomainMask, YES);
    return [[[systemPaths firstObject] stringByAppendingPathComponent: CALC_USER_PATH] stringByAppendingPathComponent: CALC_RES_PATH];
}

// Path of the file in the first of these folders that has it, else nil.
+ (NSString *)pathForFile:(NSString *)aName inFolders:(NSArray *)folders
{
    for (NSString *folder in folders)
    {
        BOOL isFolder = NO;
        NSString *path = [aName isAbsolutePath] ? aName : [folder stringByAppendingPathComponent: aName];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isFolder] && !isFolder)
            return path;
    }
    return nil;
}

// Finds a file that skins can share, such as a ROM, in the user's calculator
// folder or in the app.
+ (NSString *)pathForSharedFile:(NSString *)aName
{
    NSString *appPath = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent: CALC_RES_PATH];
    NSString *userPath = [self userCalculatorsPath];
    return [self pathForFile:aName inFolders:userPath ? @[userPath, appPath] : @[appPath]];
}

// Finds a file that a skin names: next to the skin (the current folder), else a
// shared one. Returns an absolute path, or nil if there is no such file.
+ (NSString *)pathForCalculatorFile:(NSString *)aName
{
    return [self pathForFile:aName inFolders:@[[[NSFileManager defaultManager] currentDirectoryPath]]] ?: [self pathForSharedFile: aName];
}

// Skin of a saved calculator, which may come from another computer: the same file,
// else one with the same name, else the skin that comes with the app.
+ (NSString *)pathForSkin:(NSString *)aName
{
    NSString *name = [[[aName stringByReplacingOccurrencesOfString:@"\\" withString:@"/"] lastPathComponent] stringByDeletingPathExtension];
    NSString *file = [name stringByAppendingPathExtension: @"kml"];
    return [self pathForCalculatorFile: aName]
        ?: [self pathForSharedFile: file]
        ?: [self pathForSharedFile: [name stringByAppendingPathComponent: file]]
        ?: [self pathForSharedFile: @"JEMAC.KML"]
        ?: aName;
}

// Tells the user which ROM file is missing and offers to open its folder.
+ (NSError *)errorForMissingRom:(NSString *)aName
{
    NSString *text = [NSString stringWithFormat: NSLocalizedString(@"Emu48 comes without a ROM, because it is copyrighted by Hewlett-Packard. Put your own ROM file into the folder “%@” and name it “%@”. Then click the Emu48 icon in the Dock.",@""),
                      [self userCalculatorsPath], aName];
    return [NSError errorWithDomain:[[NSBundle mainBundle] bundleIdentifier] code:kCalcErrorMissingRom userInfo:@{
        NSLocalizedDescriptionKey: NSLocalizedString(@"The calculator’s ROM is missing.",@""),
        NSLocalizedFailureReasonErrorKey: text,
        NSLocalizedRecoverySuggestionErrorKey: text,
        NSLocalizedRecoveryOptionsErrorKey: @[NSLocalizedString(@"OK",@""), NSLocalizedString(@"Show Folder",@"")],
        NSRecoveryAttempterErrorKey: [[[CalcFolderOpener alloc] init] autorelease]}];
}

+ (BOOL)isMissingRomError:(NSError *)aError
{
    return kCalcErrorMissingRom == [aError code] && [[aError domain] isEqualToString: [[NSBundle mainBundle] bundleIdentifier]];
}

+ (NSArray *)calculatorsAtPath:(NSString *)aCalcPath
                relativeToPath:(NSString *)base
{
    NSMutableArray *result = nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isFolder = NO;
    NSString *calcPath = base ? [base stringByAppendingPathComponent: aCalcPath] : aCalcPath;
    if (![fm fileExistsAtPath:calcPath isDirectory:&isFolder] || !isFolder)
        return nil;
    NSDirectoryEnumerator *dirEnum = [fm enumeratorAtPath: calcPath];
    NSString *kmlFile;
    NSString *kmlExt = (NSString *)UTTypeCopyPreferredTagWithClass((CFStringRef)@"com.dw.emu48-kml", kUTTagClassFilenameExtension);
    if (nil==kmlExt)
        return nil;
    KmlParser *parser = [[KmlParser alloc] init];
    result = [NSMutableArray array];
    while ((kmlFile = [dirEnum nextObject]))
    {
        if (NSOrderedSame != [[kmlFile pathExtension] caseInsensitiveCompare: kmlExt])
            continue;
        NSString *kmlPath = [calcPath stringByAppendingPathComponent: kmlFile];
        KmlParseResult *kml = [parser LoadKMLGlobal: kmlPath];
        if (nil == kml)
            continue;
        NSString *title = [kml stringForBlockId:TOK_GLOBAL commandId:TOK_TITLE atIndex:0];
        if (nil == title)
            title = NSLocalizedString(@"Untitled", @"");
        NSString *author = [kml stringForBlockId:TOK_GLOBAL commandId:TOK_AUTHOR atIndex:0];
        if (nil == author)
            author = NSLocalizedString(@"<Unknown Author>", @"");
        NSString *model = [kml stringForBlockId:TOK_GLOBAL commandId:TOK_MODEL atIndex:0];
        if (nil == model)
            model = @"";
        NSString *imagePath = [kml stringForBlockId:TOK_GLOBAL commandId:TOK_BITMAP atIndex:0];

        NSMutableDictionary *calc = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                                     title,  @"title",
                                     author, @"author",
                                     model,  @"model",
                                     base ? [aCalcPath stringByAppendingPathComponent: kmlFile] : kmlPath, @"path",
                                     nil];
        if (imagePath && [imagePath length]>0)
        {
            [calc setObject:[[kmlPath stringByDeletingLastPathComponent] stringByAppendingPathComponent: imagePath] forKey:@"imagePath"];
        }
        
        [result addObject: calc];
    }
    [parser release];
    [kmlExt release];
    //return result;

    NSArray *sortedResult;
    sortedResult = [result sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        NSString *first = ((NSMutableDictionary *)a)[@"title"];
        NSString *second = ((NSMutableDictionary *)b)[@"title"];
        return [first compare:second];
    }];
    return sortedResult;
}

- (NSMutableArray *)calculators
{
    return calculators;
}

- (void)setCalculators:(NSArray *)aCalculators
{
    [calculators setArray: aCalculators];
}

- (void)refreshCalculators:(id)aArg
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMutableArray *allCalcs = [NSMutableArray array];
    if (standardCalcs)
        [allCalcs addObjectsFromArray: standardCalcs];
    // First search user's home directory (create calc folder on first run)
    NSString *calcPath = [[self class] userCalculatorsPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isFolder = NO;
    if (calcPath)
    {
        if (![fm fileExistsAtPath:calcPath isDirectory:&isFolder])
        {
            NSArray *pathComponents = [calcPath pathComponents];
            NSString *parentPath = @"";
            NSString *pathComp;
            NSEnumerator *pathEnum = [pathComponents objectEnumerator];
            while ((pathComp = [pathEnum nextObject]))
            {
                parentPath = [parentPath stringByAppendingPathComponent: pathComp];
                if (![fm fileExistsAtPath:parentPath isDirectory:&isFolder])
                {
                    NSError *error = nil;
                    [fm createDirectoryAtPath:parentPath withIntermediateDirectories:YES attributes:nil error:&error];
                    if (error)
                        NSLog(@"%@", [error localizedDescription]);
                }
            }
        }
        else if (!isFolder)
            return;
        NSArray *userCalcs = [[self class] calculatorsAtPath:calcPath relativeToPath:nil];
        if (userCalcs && [userCalcs count]>0)
        {
            [allCalcs addObjectsFromArray: userCalcs];
        }
    }
#if !TARGET_OS_IPHONE
    // Add all calcs found in system directories too
    NSArray *systemPaths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSLocalDomainMask | NSNetworkDomainMask, YES);
    NSEnumerator *dirEnum = [systemPaths objectEnumerator];
    while ((calcPath = [dirEnum nextObject]))
    {
        NSArray *userCalcs = [[self class] calculatorsAtPath:[[calcPath stringByAppendingPathComponent: CALC_USER_PATH] stringByAppendingPathComponent: CALC_RES_PATH] relativeToPath:nil];
        if (userCalcs && [userCalcs count]>0)
        {
            [allCalcs addObjectsFromArray: userCalcs];
        }
    }
#endif

    [self setCalculators: allCalcs];

    int result = 0;
    id path = [[NSUserDefaults standardUserDefaults] objectForKey: @"DefaultCalculator"];
    if (path && [path isKindOfClass: [NSString class]])
    {
        int i;
        int count = (int)[allCalcs count];
        NSDictionary *calc;
        for (i = 0; i < count; ++i)
        {
            calc = [allCalcs objectAtIndex: i];
            if ([[calc objectForKey: @"path"] isEqualToString: path])
            {
                result = i;
                break;
            }
        }
    }
    defaultCalculator = result;

    [pool release];
}
@end
