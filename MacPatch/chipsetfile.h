//
//  chipsetfile.h
//  emu48
//
//  Saved calculators contain the CHIPSET structure as it is in memory, so its
//  layout depends on the emulator that wrote the file.
//

#import "pch.h"
#import "EMU48.H"

// Converts the structure from a file of Emu48 for Windows, a 32-bit Emu48 for
// Mac or m48. Returns NO if no emulator is known to write this size. The size of
// the card in port 2 is in nibbles for m48, otherwise in KB.
BOOL ConvertChipset(const void *data, DWORD size, CHIPSET *chipset);
