//
//  folderplace.m
//  emu48
//

#import "folderplace.h"

@implementation FolderPlace

- (id)initWithFolder:(NSString *)folder
{
    self = [super init];
    if (self)
        path = [[folder pathComponents] retain];
    return self;
}

- (void)dealloc
{
    [path release];
    [super dealloc];
}

- (NSArray *)path { return path; }
- (NSString *)folder { return [NSString pathWithComponents: path]; }

- (NSArray<TransferItem *> *)itemsWithError:(NSError **)error
{
    NSArray *keys = @[NSURLNameKey, NSURLFileSizeKey, NSURLIsDirectoryKey, NSURLIsPackageKey, NSURLLocalizedTypeDescriptionKey];
    NSArray *urls = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:[NSURL fileURLWithPath: [self folder]] includingPropertiesForKeys:keys
                                                                     options:NSDirectoryEnumerationSkipsHiddenFiles error:error];
    if (nil == urls)
        return nil;
    NSMutableArray *items = [NSMutableArray array];
    for (NSURL *url in urls)
    {
        NSDictionary *values = [url resourceValuesForKeys:keys error:NULL];
        TransferItem *item = [[[TransferItem alloc] init] autorelease];
        item.name = [url lastPathComponent];
        item.kind = values[NSURLLocalizedTypeDescriptionKey];
        item.size = [values[NSURLFileSizeKey] doubleValue];
        item.isDirectory = [values[NSURLIsDirectoryKey] boolValue] && ![values[NSURLIsPackageKey] boolValue];
        [items addObject: item];
    }
    [items sortUsingDescriptors: @[[NSSortDescriptor sortDescriptorWithKey:@"isDirectory" ascending:NO],
                                   [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedStandardCompare:)]]];
    return items;
}

- (BOOL)changeToPath:(NSArray<NSString *> *)newPath error:(NSError **)error
{
    if (nil == [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[NSString pathWithComponents: newPath] error:error])
        return NO;
    [path autorelease];
    path = [newPath copy];
    return YES;
}

- (NSString *)pathOfName:(NSString *)name
{
    return [[self folder] stringByAppendingPathComponent: name];
}

- (BOOL)makeDirectory:(NSString *)name error:(NSError **)error
{
    return [[NSFileManager defaultManager] createDirectoryAtPath:[self pathOfName: name] withIntermediateDirectories:NO attributes:nil error:error];
}

- (BOOL)removeItem:(TransferItem *)item error:(NSError **)error
{
    return [[NSFileManager defaultManager] trashItemAtURL:[NSURL fileURLWithPath: [self pathOfName: item.name]] resultingItemURL:NULL error:error];
}

- (NSData *)contentsOfItem:(TransferItem *)item progress:(TransferProgress)progress error:(NSError **)error
{
    return [NSData dataWithContentsOfFile:[self pathOfName: item.name] options:0 error:error];
}

- (BOOL)writeContents:(NSData *)contents name:(NSString *)name progress:(TransferProgress)progress error:(NSError **)error
{
    return [contents writeToFile:[self pathOfName: name] options:NSDataWritingAtomic error:error];
}

- (NSString *)validNameForName:(NSString *)name
{
    name = [[name stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByReplacingOccurrencesOfString:@":" withString:@"-"];
    return [name hasPrefix: @"."] ? [@"_" stringByAppendingString: name] : name;
}
@end
