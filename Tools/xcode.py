"""Command line builds of Emu48.app, shared by the scripts in this repository."""

import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
XCODE = Path("/Applications/Xcode.app/Contents/Developer")
UNIVERSAL_BUILD = ("ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO")
LSREGISTER = Path(
    "/System/Library/Frameworks/CoreServices.framework/Frameworks"
    "/LaunchServices.framework/Support/lsregister"
)


def app_path(derived_data: Path) -> Path:
    """Where build() puts the app."""
    return derived_data / "Build/Products/Deployment/Emu48.app"


def build(derived_data: Path, *settings: str, source: Path = ROOT) -> Path:
    """Build the app and return its path; exits with the compiler errors if that fails.

    settings are extra build settings such as "NAME=value"; source is the
    folder with the project.
    """
    app = app_path(derived_data)
    env = dict(os.environ)
    if XCODE.exists():
        env.setdefault("DEVELOPER_DIR", str(XCODE))
    shutil.rmtree(app, ignore_errors=True)
    log = subprocess.run(
        [
            "xcodebuild", "-project", "emu48.xcodeproj", "-scheme", "Emu48",
            "-configuration", "Deployment", "-derivedDataPath", str(derived_data),
            *settings, "build",
        ],
        cwd=source, env=env, capture_output=True, text=True,
    )
    # The build registers the app as a handler for calculator files.
    subprocess.run([str(LSREGISTER), "-u", str(app)], capture_output=True)
    if log.returncode:
        errors = [line for line in log.stdout.splitlines() if "error:" in line]
        sys.exit("\n".join(errors) or log.stdout[-3000:] + log.stderr[-3000:])
    return app
