//
//  SkinImporter.m
//  emu48
//

#import "SkinImporter.h"
#import "CalcPrefController.h"
#import <Cocoa/Cocoa.h>

#define MAX_FILES       5000                // to search in a folder
#define MAX_FILE_SIZE   (32 * 1024 * 1024)
#define MAX_INCLUDES    16

@interface SkinImport ()
- (void)addInstalled:(NSString *)path;
- (void)addExisting:(NSString *)name;
- (void)addProblem:(NSString *)problem with:(NSString *)name;
@end

@implementation SkinImport
- (id)init
{
    self = [super init];
    if (self)
    {
        installed = [[NSMutableArray alloc] init];
        existing = [[NSMutableArray alloc] init];
        problems = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [installed release];
    [existing release];
    [problems release];
    [super dealloc];
}

- (NSArray *)installed { return installed; }
- (NSArray *)existing { return existing; }
- (NSArray *)problems { return problems; }
- (void)addInstalled:(NSString *)path { [installed addObject: path]; }
- (void)addExisting:(NSString *)name { [existing addObject: name]; }
- (void)addProblem:(NSString *)problem with:(NSString *)name
{
    [problems addObject: [NSString stringWithFormat: @"%@: %@", name, problem]];
}
@end


// Contents of a regular file, nil for links, folders and very large files.
static NSData *FileData(NSString *path)
{
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (![[attributes fileType] isEqualToString: NSFileTypeRegular] || [attributes fileSize] > MAX_FILE_SIZE)
        return nil;
    return [NSData dataWithContentsOfFile: path];
}

// Values of a command in a KML text, such as the names after "Include".
static NSArray *ValuesOfCommand(NSString *command, NSString *text)
{
    NSMutableArray *values = [NSMutableArray array];
    NSString *pattern = [NSString stringWithFormat: @"^[ \\t]*%@[ \\t]+\"([^\"]*)\"", command];
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:pattern
        options:NSRegularExpressionCaseInsensitive | NSRegularExpressionAnchorsMatchLines error:NULL];
    for (NSTextCheckingResult *match in [expression matchesInString:text options:0 range:NSMakeRange(0, [text length])])
        [values addObject: [text substringWithRange: [match rangeAtIndex: 1]]];
    return values;
}

static NSString *TextFromData(NSData *data)
{
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    return text ?: [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
}


@implementation SkinImporter

+ (NSString *)nameOfModel:(NSString *)model
{
    NSDictionary *names = @{@"S": @"HP 48SX", @"6": @"HP 38G", @"A": @"HP 38G", @"E": @"HP 39G/40G", @"X": @"HP 49G",
                            @"P": @"HP 39g+", @"2": @"HP 48gII", @"Q": @"HP 49g+/50g"};
    return names[model] ?: NSLocalizedString(@"an unknown calculator",@"");
}

// Files of a skin, by name, or nil with the reason why it cannot be used.
+ (NSDictionary *)filesOfSkin:(NSString *)kmlPath problem:(NSString **)problem
{
    NSString *folder = [kmlPath stringByDeletingLastPathComponent];
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSData *kml = FileData(kmlPath);
    if (nil == kml)
    {
        *problem = NSLocalizedString(@"The file cannot be read.",@"");
        return nil;
    }
    files[[kmlPath lastPathComponent]] = kml;

    NSMutableArray *texts = [NSMutableArray arrayWithObject: TextFromData(kml)];
    NSString *model = [ValuesOfCommand(@"Model", texts[0]) firstObject];
    if (nil == model || ![[model uppercaseString] hasPrefix: @"G"])
    {
        *problem = nil == model ? NSLocalizedString(@"This is not a skin for Emu48.",@"")
            : [NSString stringWithFormat: NSLocalizedString(@"This skin is for %@. Emu48 supports the HP 48GX.",@""), [self nameOfModel: [[model uppercaseString] substringToIndex: MIN(1, [model length])]]];
        return nil;
    }

    NSUInteger i;
    BOOL hasBitmap = NO;
    for (i = 0; i < [texts count]; ++i)
    {
        for (NSString *command in @[@"Bitmap", @"Include", @"Rom", @"Patch"])
        {
            for (NSString *name in ValuesOfCommand(command, texts[i]))
            {
                const BOOL isPlain = [name length] > 0 && NSNotFound == [name rangeOfCharacterFromSet: [NSCharacterSet characterSetWithCharactersInString: @"/\\:"]].location && ![name hasPrefix: @"."];
                const BOOL isShared = isPlain && nil != [CalcPrefController pathForSharedFile: name];
                const BOOL isRomOrPatch = [command isEqualToString: @"Rom"] || [command isEqualToString: @"Patch"];
                NSData *data = isPlain && !(isRomOrPatch && isShared) ? FileData([folder stringByAppendingPathComponent: name]) : nil;
                if (data)
                    files[name] = data;
                else if (!isRomOrPatch && ([command isEqualToString: @"Bitmap"] || !isShared))
                {
                    *problem = [NSString stringWithFormat: NSLocalizedString(@"The file “%@” is missing.",@""), name];
                    return nil;
                }
                if ([command isEqualToString: @"Bitmap"])
                {
                    if (nil == [[[NSImage alloc] initWithData: data] autorelease])
                    {
                        *problem = [NSString stringWithFormat: NSLocalizedString(@"The picture “%@” cannot be read.",@""), name];
                        return nil;
                    }
                    hasBitmap = YES;
                }
                if (data && [command isEqualToString: @"Include"] && [texts count] < MAX_INCLUDES)
                    [texts addObject: TextFromData(data)];
            }
        }
    }
    if (!hasBitmap)
    {
        *problem = NSLocalizedString(@"It does not name a picture of the calculator.",@"");
        return nil;
    }
    return files;
}

+ (void)importSkin:(NSString *)kmlPath replacing:(BOOL)replace result:(SkinImport *)result
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *name = [[kmlPath lastPathComponent] stringByDeletingPathExtension];
    NSString *target = [[CalcPrefController userCalculatorsPath] stringByAppendingPathComponent: name];
    NSString *problem = nil;
    NSError *error = nil;
    NSDictionary *files = [self filesOfSkin:kmlPath problem:&problem];
    if (nil == files)
    {
        [result addProblem:problem with:[kmlPath lastPathComponent]];
        return;
    }
    if ([fm fileExistsAtPath: target])
    {
        if (!replace)
        {
            [result addExisting: name];
            return;
        }
        if (![fm trashItemAtURL:[NSURL fileURLWithPath: target] resultingItemURL:NULL error:&error])
        {
            [result addProblem:[error localizedDescription] with:name];
            return;
        }
    }
    BOOL written = [fm createDirectoryAtPath:target withIntermediateDirectories:YES attributes:nil error:&error];
    for (NSString *file in files)
        written = written && [files[file] writeToFile:[target stringByAppendingPathComponent: file] options:NSDataWritingAtomic error:&error];
    if (written)
        [result addInstalled: [target stringByAppendingPathComponent: [kmlPath lastPathComponent]]];
    else
        [result addProblem:[error localizedDescription] with:name];
}

+ (BOOL)extractArchive:(NSString *)archive to:(NSString *)folder
{
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setExecutableURL: [NSURL fileURLWithPath: @"/usr/bin/unzip"]];
    [task setArguments: @[@"-qq", @"-o", archive, @"-d", folder]];
    [task setStandardInput: [NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput: [NSFileHandle fileHandleWithNullDevice]];
    [task setStandardError: [NSFileHandle fileHandleWithNullDevice]];
    if (![task launchAndReturnError: NULL])
        return NO;
    [task waitUntilExit];
    return [task terminationStatus] <= 1;   // 1 is only a warning
}

+ (SkinImport *)importFrom:(NSString *)path replacing:(BOOL)replace
{
    SkinImport *result = [[[SkinImport alloc] init] autorelease];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *extracted = nil;
    NSString *name = [path lastPathComponent];
    BOOL isFolder = NO;
    if ([[path pathExtension] caseInsensitiveCompare: @"zip"] == NSOrderedSame)
    {
        extracted = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
        [fm createDirectoryAtPath:extracted withIntermediateDirectories:YES attributes:nil error:NULL];
        if (![self extractArchive:path to:extracted])
            [result addProblem:NSLocalizedString(@"The archive cannot be opened.",@"") with:name];
        path = extracted;
    }
    [fm fileExistsAtPath:path isDirectory:&isFolder];
    if (isFolder)
    {
        NSUInteger searched = 0, found = 0;
        for (NSString *file in [fm enumeratorAtPath: path])
        {
            if (++searched > MAX_FILES)
                break;
            if ([[file pathExtension] caseInsensitiveCompare: @"kml"] != NSOrderedSame || [[file lastPathComponent] hasPrefix: @"."])
                continue;
            ++found;
            [self importSkin:[path stringByAppendingPathComponent: file] replacing:replace result:result];
        }
        if (0 == found && 0 == [[result problems] count])
            [result addProblem:NSLocalizedString(@"There is no skin (KML file) in it.",@"") with:name];
    }
    else
        [self importSkin:path replacing:replace result:result];
    if (extracted)
        [fm removeItemAtPath:extracted error:NULL];
    return result;
}
@end
