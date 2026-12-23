//
//  chipsetfile.m
//  emu48
//

#import "chipsetfile.h"

// All members before and after the memory pointers, in the order of CHIPSET.
// The size of a FLAG, a BOOL, differs between systems.
#define MEMBERS_BEFORE_POINTERS(VALUE, ARRAY, FLAG) \
    VALUE(SWORD, nPosX) VALUE(SWORD, nPosY) VALUE(BYTE, type) VALUE(DWORD, Port0Size) VALUE(DWORD, Port1Size) VALUE(DWORD, Port2Size)

#define MEMBERS_AFTER_POINTERS(VALUE, ARRAY, FLAG) \
    VALUE(DWORD, pc) VALUE(DWORD, d0) VALUE(DWORD, d1) VALUE(DWORD, rstkp) ARRAY(DWORD, rstk, 8) \
    ARRAY(BYTE, A, 16) ARRAY(BYTE, B, 16) ARRAY(BYTE, C, 16) ARRAY(BYTE, D, 16) \
    ARRAY(BYTE, R0, 16) ARRAY(BYTE, R1, 16) ARRAY(BYTE, R2, 16) ARRAY(BYTE, R3, 16) ARRAY(BYTE, R4, 16) ARRAY(BYTE, ST, 4) \
    VALUE(BYTE, HST) VALUE(BYTE, P) VALUE(WORD, out) VALUE(WORD, in) \
    FLAG(SoftInt) FLAG(Shutdn) FLAG(mode_dec) FLAG(inte) FLAG(intk) FLAG(intd) FLAG(carry) \
    VALUE(WORD, crc) VALUE(WORD, wPort2Crc) VALUE(WORD, wRomCrc) \
    VALUE(DWORD, cycles) VALUE(DWORD, cycles_reserved) VALUE(DWORD, dwKdnCycles) \
    VALUE(DWORD, Bank_FF) VALUE(DWORD, FlashRomState) VALUE(BYTE, cards_status) ARRAY(BYTE, IORam, 64) VALUE(DWORD, IOBase) FLAG(IOCfig) \
    VALUE(BYTE, P0Base) VALUE(BYTE, BSBase) VALUE(BYTE, P1Base) VALUE(BYTE, P2Base) \
    VALUE(BYTE, P0Size) VALUE(BYTE, BSSize) VALUE(BYTE, P1Size) VALUE(BYTE, P2Size) \
    VALUE(BYTE, P0End) VALUE(BYTE, BSEnd) VALUE(BYTE, P1End) VALUE(BYTE, P2End) \
    FLAG(P0Cfig) FLAG(BSCfig) FLAG(P1Cfig) FLAG(P2Cfig) FLAG(P0Cfg2) FLAG(BSCfg2) FLAG(P1Cfg2) FLAG(P2Cfg2) \
    VALUE(BYTE, t1) VALUE(DWORD, t2) FLAG(bShutdnWake) ARRAY(BYTE, Keyboard_Row, 9) VALUE(WORD, IR15X) VALUE(DWORD, Keyboard_State) \
    VALUE(SWORD, loffset) VALUE(DWORD, width) VALUE(DWORD, boffset) VALUE(DWORD, lcounter) VALUE(DWORD, sync) VALUE(BYTE, contrast) FLAG(dispon) \
    VALUE(DWORD, start1) VALUE(DWORD, start12) VALUE(DWORD, end1) VALUE(DWORD, start2) VALUE(DWORD, end2)

#define DECLARE_VALUE(type, name)           type name;
#define DECLARE_ARRAY(type, name, count)    type name[count];
#define DECLARE_INT32_BOOL(name)            DWORD name;
#define DECLARE_INT8_BOOL(name)             BYTE name;

// Emu48 for Windows
typedef struct
{
    MEMBERS_BEFORE_POINTERS(DECLARE_VALUE, DECLARE_ARRAY, DECLARE_INT32_BOOL)
    DWORD pointers[3];
    MEMBERS_AFTER_POINTERS(DECLARE_VALUE, DECLARE_ARRAY, DECLARE_INT32_BOOL)
} WindowsChipset;

// m48 and 32-bit versions for the Mac
typedef struct
{
    MEMBERS_BEFORE_POINTERS(DECLARE_VALUE, DECLARE_ARRAY, DECLARE_INT8_BOOL)
    DWORD pointers[3];
    MEMBERS_AFTER_POINTERS(DECLARE_VALUE, DECLARE_ARRAY, DECLARE_INT8_BOOL)
    DWORD header[3];
    BYTE  headerMemory[4096 * 2];
} Apple32Chipset;

_Static_assert(sizeof(WindowsChipset) == 488, "size in files of Emu48 1.68");
_Static_assert(sizeof(Apple32Chipset) == 8632, "size in files of m48");

#define COPY_VALUE(type, name)              chipset->name = source->name;
#define COPY_ARRAY(type, name, count)       memcpy(chipset->name, source->name, sizeof(source->name));
#define COPY_BOOL(name)                     chipset->name = 0 != source->name;

#define COPY_MEMBERS(Layout) \
    do { \
        const Layout *source = data; \
        MEMBERS_BEFORE_POINTERS(COPY_VALUE, COPY_ARRAY, COPY_BOOL) \
        MEMBERS_AFTER_POINTERS(COPY_VALUE, COPY_ARRAY, COPY_BOOL) \
    } while (0)

BOOL ConvertChipset(const void *data, DWORD size, CHIPSET *chipset)
{
    ZeroMemory(chipset, sizeof(*chipset));
    if (sizeof(WindowsChipset) == size)
        COPY_MEMBERS(WindowsChipset);
    else if (sizeof(Apple32Chipset) == size)
        COPY_MEMBERS(Apple32Chipset);
    else
        return NO;
    return YES;
}
