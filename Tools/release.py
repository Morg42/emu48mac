#!/usr/bin/env python3
"""Package Emu48 for download: universal, signed, notarized and without a ROM.

The app is built from the last commit, not from the working folder, so nothing
that git ignores gets into it. Without --profile the package is only signed,
which is enough to try it but not to publish it: macOS blocks it on other Macs.

Signing needs a "Developer ID Application" certificate in the keychain. The
profile holds the login for Apple's notary service; create it once with

    xcrun notarytool store-credentials <profile>
"""

import argparse
import json
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path

from xcode import ROOT, UNIVERSAL_BUILD, build

DIST = ROOT / "dist"
CERTIFICATE = "Developer ID Application"
ROM_SUFFIXES = {".48g", ".48s", ".49g", ".38g", ".39g", ".rom"}


def run(*command: str | Path) -> str:
    """Run a command and return its output; exits with its messages if it fails."""
    result = subprocess.run([str(part) for part in command], capture_output=True, text=True)
    if result.returncode:
        sys.exit(f"{command[0]} failed:\n{result.stdout}{result.stderr}")
    return result.stdout


def export_commit(folder: Path) -> Path:
    """Write the files of the last commit to folder and return the project's folder."""
    archive = folder / "source.tar"
    source = folder / "source"
    source.mkdir()
    run("git", "-C", ROOT, "archive", "--output", archive, "HEAD")
    run("tar", "-xf", archive, "-C", source)
    return source


def check_no_rom(app: Path) -> None:
    """Exit if the app contains a file named like a calculator ROM."""
    roms = [path.name for path in app.rglob("*") if path.suffix.lower() in ROM_SUFFIXES]
    if roms:
        sys.exit(f"the app contains a ROM: {', '.join(roms)}")


def sign(app: Path, timestamp: bool) -> None:
    """Sign the app as the notary service requires; the timestamp comes from Apple's server."""
    option = "--timestamp" if timestamp else "--timestamp=none"
    run("codesign", "--force", "--options", "runtime", option, "--sign", CERTIFICATE, app)
    run("codesign", "--verify", "--deep", "--strict", app)


def package(app: Path, archive: Path) -> None:
    """Zip the app the way the Finder does."""
    run("ditto", "-c", "-k", "--keepParent", app, archive)


def notarize(app: Path, folder: Path, profile: str) -> None:
    """Have Apple check the app and attach the ticket to it; folder is for temporary files."""
    archive = folder / "submission.zip"
    package(app, archive)
    result = json.loads(run(
        "xcrun", "notarytool", "submit", archive, "--keychain-profile", profile, "--wait", "--output-format", "json"
    ))
    if result["status"] != "Accepted":
        log = run("xcrun", "notarytool", "log", result["id"], "--keychain-profile", profile)
        sys.exit(f"Apple did not accept the app: {result['status']}\n{log}")
    run("xcrun", "stapler", "staple", app)
    run("spctl", "--assess", "--type", "execute", app)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--profile", help="notarize with this notarytool keychain profile")
    profile = parser.parse_args().profile

    with tempfile.TemporaryDirectory(prefix="emu48-release-") as name:
        folder = Path(name)
        app = build(folder / "build", *UNIVERSAL_BUILD, source=export_commit(folder))
        check_no_rom(app)
        sign(app, timestamp=bool(profile))
        version = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
        DIST.mkdir(exist_ok=True)
        archive = DIST / f"Emu48-{version}{'' if profile else '-not-notarized'}.zip"
        archive.unlink(missing_ok=True)
        if profile:
            notarize(app, folder, profile)
        package(app, archive)
    print(f"created {archive}")


if __name__ == "__main__":
    main()
