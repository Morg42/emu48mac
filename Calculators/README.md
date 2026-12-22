# Calculators

Everything in this folder is copied into the app when it is built.

| File | What it is | Author |
| --- | --- | --- |
| `JEMAC.KML`, `JEMAC.BMP` | Skin "Jemac's Gx", the default | Jeffery L. McMahan |
| `real48gx.kml`, `real48gx.bmp` | Skin "Eric's Real 48GX", based on a scan by Hewlett-Packard | Eric Rechlin |
| `KEYBOARD.KMI` | Keyboard layout used by the JEMAC skin | came with Emu48 for Mac |
| `BEEP.48` | ROM patch that plays the calculator's sounds through the Mac | came with Emu48 for Mac |
| `ROM.48G` | HP 48GX ROM, **not included** | Hewlett-Packard |

The GPL of the program does not cover the skins; they belong to their authors.

## Adding the ROM

The ROM is copyrighted by Hewlett-Packard, so you have to supply your own, for
example read out from your HP 48GX. Name it `ROM.48G` and put it into either

- `~/Library/Application Support/Emu48/Calculators/`. If the ROM is missing, the
  app says so and can open this folder. Click its Dock icon once the ROM is there.
  You do not need to copy the skins. Or
- this folder before you build, which puts it into the app. Git ignores it here.
  The self test needs it in this folder.

The file may be packed (524,288 bytes, in either nibble order) or unpacked
(1,048,576 bytes, one nibble per byte).
