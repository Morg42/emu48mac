//
//  SkinImporter.h
//  emu48
//
//  Adds skins made for Emu48 to the user's calculator folder.
//

#import <Foundation/Foundation.h>

// What an import did.
@interface SkinImport : NSObject
{
    NSMutableArray *installed;
    NSMutableArray *existing;
    NSMutableArray *problems;
}
- (NSArray *)installed;     // paths of the KML files in the calculator folder
- (NSArray *)existing;      // names of skins left alone because they are there already
- (NSArray *)problems;      // sentences about skins that cannot be used
@end

@interface SkinImporter : NSObject

// Imports a KML file, or all skins in a folder or zip archive. Each skin gets a
// folder with only the files it needs; a replaced one goes to the Trash.
+ (SkinImport *)importFrom:(NSString *)path replacing:(BOOL)replace;
@end
