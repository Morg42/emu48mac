//
//  hptext.h
//  emu48
//
//  Text of the HP 48: its character set, and the text form of its objects.
//

#import "pch.h"

NSString *StringFromHpText(const BYTE *text, NSUInteger length);

// Characters that the HP 48 does not have become question marks.
NSData *HpTextFromString(NSString *string);

// Text that the calculator can turn into one object with OBJ→, without running
// anything: a program, list, array or name in its delimiters. The text may use
// the notation of ASCII transfers, such as \<< for «, and have their header.
// Returns nil for any other text.
NSData *HpObjectTextFromString(NSString *string);
