# Emu48 for macOS

An HP 48GX calculator for the Mac, with a debugger. This is a Cocoa port of
[Emu48][] for Windows.

- Runs on macOS 12 or later. It is tested on macOS 26 on Apple Silicon. An Intel
  build passes the self test under Rosetta, but was not tried on an Intel Mac.
- Comes with two HP 48GX skins. The emulator core also supports other HP
  calculators, but this version is neither tested with them nor has skins for them.
- **The calculator's ROM is not included.** It is copyrighted by Hewlett-Packard.
  See [Calculators/README.md](Calculators/README.md) for where to put yours.

## Version numbers

The first two numbers are the version of Emu48 for Windows up to which this app
contains the changes for the HP 48GX, the last one counts the Mac releases based on
it. So 1.68.0 is the first Mac release on the level of Emu48 1.68. Changes for other
calculators are not included.

## Install

There are two ways to get the app. Either way, you have to add your ROM: the app
tells you where to put it. The skins are already in the app.

### Download

Get the app from the [releases page](../../releases), unpack it and move it to
your Applications folder. It runs on Apple Silicon and Intel.

### Build it yourself

You need Xcode and Python 3.13 or later.

```bash
python3 Tools/install.py
```

This builds the app and puts it into `/Applications`. Options:

- `--universal` builds for Apple Silicon and Intel instead of only this Mac.
- `--folder <path>` installs somewhere else.

You can also open `emu48.xcodeproj` in Xcode and run the scheme Emu48.

## Use

- Emu48 saves the calculator every two minutes and when you quit, and reopens it
  at the next start. Saved calculators are in
  `~/Library/Application Support/Emu48/States/`.
- To get programs and data into the calculator, paste them with Cmd-V or drop a
  file on its display. Text such as `« 1 2 + »`, `{ 1 2 }` or `'X^2'` becomes that
  object; programs may also be written as `\<< 1 2 + \>>`, as is common on the web.
  Other text arrives as a string.
- The HP 48GX has a card with 128 KB in port 1, which is part of the saved
  calculator. A second card of up to 4 MB is a file, see Preferences. A new card has
  to be initialized with the command `PINIT`. Browse… also takes the cards from
  documents of the emulator m48 (`.m48`).
- To transfer data from or to a real HP 48, connect its serial cable, for example to a
  USB converter, and choose it under Calc > Serial Port. Then use the calculator's own
  commands, such as `SEND` on one side and `RECV` on the other.
- To copy files between the Mac and a real HP 48GX, choose Calc > Transfer…, run
  `SERVER` on the calculator and click Connect. Strings become text files on the Mac and
  other objects `.hp` files. Text files become strings, unless they start with `%%HP:`.
  A library arrives as a variable, which you then store in a port as usual. The menu on
  the left side switches from the folder to the emulated calculator, to copy directly
  between both calculators.
- What the calculator prints appears in the window Calc > Printer. It waits after each
  line for a real printer; `0 DELAY` turns that off.
- To add a skin made for Emu48, choose Calc > Import Skin… and select its KML file,
  its folder or the zip archive it came in. Skins for the HP 48GX are supported.

## Test

```bash
python3 Tests/selftest.py
```

This builds a separate copy of the app and operates it: keys, display, skins,
saving and reopening. It does not touch the installed app or your calculators.

## Acknowledgements and license

Emu48 was created by Sébastien Carlier and is developed by Christoph Gießelink.
The current Windows version, its sources and its manual are on
[Christoph Gießelink's Emu48 page][Emu48].

Da-Woon Jung's [Emu48 for Mac OS X][emu48mac], on which this app is based, is in
the words of its page "a port of the excellent Windows version by Christoph
Gießelink and Sebastien Carlier". It credits Pierre Tardy with the first port, for
Mac OS 8 and 9, and with help for the later one.

Marcos Trovilho, Lieven Hollevoet and Regis Cosnier continued the Mac version.
This one is based on [dgis/emu48mac][].

The program is licensed under the GNU General Public License, version 2, see
[COPYING](COPYING). The skins are not covered by it, see
[Calculators/README.md](Calculators/README.md). The app icon is based on the
JEMAC skin.

[Emu48]: https://hp.giesselink.com/emu48.htm
[emu48mac]: https://emu48mac.sourceforge.net/
[dgis/emu48mac]: https://github.com/dgis/emu48mac

# Changelog

## 1.69.0 (not released yet)

* Add a window that copies files between a real HP 48GX and the Mac or the emulated
  calculator: Calc > Transfer… It was tested between emulated calculators, but not yet
  with a real one.

## 1.68.0 (2026-12-23)

* Add a serial port: Calc > Serial Port connects the calculator to a serial port of the
  Mac, such as a USB converter with the cable of a real HP 48. It was tested with an
  HP 48GX on a Prolific converter: Kermit transfers of up to 32 KB in both directions
  arrived unchanged.
* Add a printer: what the calculator prints by infrared, for example with `PR1` or
  `PRLCD`, appears in the window Calc > Printer.
* File > Print prints a picture of the calculator, or the paper of the Printer window.
* Turn on the calculator's alert sign when the battery of the Mac is low.
* Import skins with Calc > Import Skin…
* Say why a skin cannot be used when changing it.
* File > Switch Calculator lists all saved calculators and opens an empty one or a file.
  The open one is saved before: only one can be open.
* Call the appearance of the calculator a skin in all menus.
* Fix a crash that could happen when closing a calculator.
* Open calculators saved by Emu48 for Windows and by m48 (`.m48`). They are saved as
  a new calculator; the original file stays as it is.
* Use memory cards from documents of the emulator m48 and from packed images.
* Open a saved calculator with the default skin if its own skin is missing.
* Show 36 register instructions in the debugger, as Emu48 1.68 does.
* Fix creating and choosing a memory card for port 2 in the settings.

## 1.47.5 (2026-12-23)

* Paste programs, lists, arrays and expressions as objects instead of text, also in
  the notation with `\<< \>>`. Text files can be dropped on the calculator, too.
* Accept packed ROM files with the nibbles in the other order.
* Play sound that programs make themselves, such as games. This emulates the beeper
  like Emu48 1.68.
* Play beeps one after the other instead of cutting them off.
* Use a current audio system of macOS instead of OpenAL.

## 1.47.4 (2026-12-22)

* Fix copying numbers from the stack: exponents were missing, and numbers with 12
  digits from 1E12 to 1E14 were copied 10 to 1000 times too small.
* Copy and paste special characters such as → and π, which arrived as wrong characters.
* Take over from Emu48 1.68:
  * Copy and paste complex numbers.
  * Paste numbers with spaces around them, with a decimal comma or with thousands
    separators as numbers instead of text.

## 1.47.3 (2026-12-22)

* Fix the app quitting when a calculator program contains an invalid instruction.
* Take over fixes from Emu48 1.68:
  * Execute 36 register instructions that were treated as invalid.
  * Read instructions correctly that cross from one memory page to the next.
  * Let the calculator go to sleep while ON is held.

## 1.47.2 (2026-12-22)

* Build with Xcode 27 for Apple Silicon; the minimum is now macOS 12.
* Fix the calculator display, which stayed empty.
* Fix lost key presses.
* Fix a crash and a hang when changing the skin of a running calculator.
* Fix a hang when closing a calculator that is paused in the debugger.
* Fix opening skins, which macOS takes for Google Earth files.
* Save the calculator every two minutes and on quitting, and reopen it at the next start.
* Bring back a closed calculator by clicking the Dock icon.
* Keep the debugger windows visible in the background and let them follow light and dark mode.
* Include only HP 48GX skins, with JEMAC as the default.
* Remove the ROMs. Skins can share a ROM, and the app says which one is missing.
* New icon.
* New app identifier, `io.github.morg42.emu48`, so preferences set in 1.47.1 start afresh.
* Add an install script and an automated self test.

## 1.47.01 (2018-10-05)

* Convert and update the old unfinished xcode project to a stable xcode 9/10 project.
* Fix "Change KML Script...".
* Fix the document Open/Close/Save.
* Fix load/save state for the file type.
* Fix and allow the option RealSpeed.
* Fix emulation speed by changing the QueryPerformanceFrequency() and QueryPerformanceCounter() functions!
* Fix and allow the option GreyScale.
* Fix and allow the option Always on top.
* Fix Memory cards for the port 1 and 2.
* Fix the option save on exit.
* Implement the option LoadObjectWarning.
* Allow to save the calculator location.
* Update with the latest ROMs and KMLs.
* Remove build warnings.
* Fix dragging Screen issue.
* Prevent crash.
* Sort the KML files in the new calc menu.
* Improve the debugger.
* Fix the keyboard issues by converting windows shortcuts to macos shortcuts.
* Save with .E38 / .E39 / .E48 / .E49 following the loaded ROM.
* Fix the sound patch.
* Fix the comments parsing in the KML files.
