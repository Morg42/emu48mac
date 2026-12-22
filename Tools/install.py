#!/usr/bin/env python3
"""Build Emu48 and install it in /Applications, replacing an installed copy."""

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from xcode import LSREGISTER, ROOT, UNIVERSAL_BUILD, build

DERIVED_DATA = Path.home() / "Library/Caches/emu48-build"
BUNDLE_IDS = {"io.github.morg42.emu48", "com.dw.emu48"}  # the second one up to version 1.47.1
ICON = ROOT / "Icons/EM48-freestanding.icns"
ROM = ROOT / "Calculators/ROM.48G"
SET_ICON = """
ObjC.import("AppKit");
function run([icon, app]) {
    const image = $.NSImage.alloc.initWithContentsOfFile(icon);
    return $.NSWorkspace.sharedWorkspace.setIconForFileOptions(image, app, 0);
}
"""


def set_finder_icon(app: Path) -> None:
    """Give the app a custom icon, which macOS shows without a tile behind it."""
    result = subprocess.run(
        ["osascript", "-l", "JavaScript", "-e", SET_ICON, str(ICON), str(app)],
        capture_output=True, text=True,
    )
    if result.stdout.strip() != "true":
        sys.exit(f"cannot set the icon: {result.stderr or result.stdout}")


def is_running(app: Path) -> bool:
    """Whether a process runs from this copy of the app."""
    processes = subprocess.run(["ps", "-axo", "comm="], capture_output=True, text=True, check=True)
    return str(app / "Contents/MacOS/Emu48") in processes.stdout.splitlines()


def bundle_id(app: Path) -> str:
    """Bundle id of an app, empty if it has none."""
    plist = app / "Contents/Info.plist"
    result = subprocess.run(
        ["plutil", "-extract", "CFBundleIdentifier", "raw", str(plist)], capture_output=True, text=True
    )
    return result.stdout.strip() if result.returncode == 0 else ""


def install(built: Path, target: Path) -> None:
    """Put a finished copy next to target, then swap it in."""
    with tempfile.TemporaryDirectory(prefix=".emu48-install-", dir=target.parent) as folder:
        fresh = Path(folder) / target.name
        subprocess.run(["ditto", str(built), str(fresh)], check=True)
        set_finder_icon(fresh)
        subprocess.run(["codesign", "--verify", "--deep", str(fresh)], check=True)
        previous = Path(folder) / "previous.app"
        if target.exists():
            target.rename(previous)
        try:
            fresh.rename(target)
        except OSError:
            if previous.exists():
                previous.rename(target)
            raise
    subprocess.run([str(LSREGISTER), "-f", str(target)], check=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--folder", type=Path, default=Path("/Applications"), help="where to install (default: %(default)s)")
    parser.add_argument("--universal", action="store_true", help="build for Apple Silicon and Intel, not just this Mac")
    args = parser.parse_args()
    target = args.folder.resolve() / "Emu48.app"

    if target.exists() and bundle_id(target) not in BUNDLE_IDS:
        sys.exit(f"{target} is a different app")
    if is_running(target):
        sys.exit("Emu48 is running; quit it first")
    built = build(DERIVED_DATA, *(UNIVERSAL_BUILD if args.universal else ()))
    if is_running(target):
        sys.exit("Emu48 was started meanwhile; quit it first")
    install(built, target)
    print(f"installed {target}")
    if not ROM.exists():
        print("This build contains no ROM; see Calculators/README.md for how to add one.")


if __name__ == "__main__":
    main()
