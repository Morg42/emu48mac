#!/usr/bin/env python3
"""Build and run emu48's in-app self test (see macosx/SelfTest.m).

Every skin in Calculators/ is tested; there is no list to maintain. The test
build has its own bundle id and each run its own home folder, so the installed
app, its preferences and saved calculators are not touched. Its windows are
invisible and it does not appear in the Dock.
"""

import argparse
import os
import random
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DERIVED_DATA = Path.home() / "Library/Caches/emu48-selftest"
APP = DERIVED_DATA / "Build/Products/Deployment/Emu48.app"
XCODE = Path("/Applications/Xcode.app/Contents/Developer")
LSREGISTER = Path(
    "/System/Library/Frameworks/CoreServices.framework/Frameworks"
    "/LaunchServices.framework/Support/lsregister"
)
RUN_TIMEOUT = 90
PARALLEL_RUNS = 5
STALL_SECONDS = 0.08


@dataclass
class Launch:
    """One start of the test app; without a document it opens what a user would see."""

    scenario: str
    document: str | None = None
    stalls: bool = False


@dataclass
class Case:
    """Launches that share one home folder and run in sequence."""

    name: str
    launches: list[Launch]


@dataclass
class Result:
    """Outcome of a case: the app's check lines plus failures seen from outside."""

    name: str
    lines: list[str]

    @property
    def failures(self) -> list[str]:
        return [line for line in self.lines if line.startswith("FAIL")]


def build() -> None:
    """Build the test app; exits with the compiler errors if that fails."""
    env = dict(os.environ)
    if XCODE.exists():
        env.setdefault("DEVELOPER_DIR", str(XCODE))
    shutil.rmtree(APP, ignore_errors=True)
    log = subprocess.run(
        [
            "xcodebuild", "-project", "emu48.xcodeproj", "-scheme", "Emu48",
            "-configuration", "Deployment", "-derivedDataPath", str(DERIVED_DATA),
            "PRODUCT_BUNDLE_IDENTIFIER=com.dw.emu48.selftest",
            "GCC_PREPROCESSOR_DEFINITIONS=EMU48_SELFTEST=1", "build",
        ],
        cwd=ROOT, env=env, capture_output=True, text=True,
    )
    # The build registers the app as a handler for calculator files.
    subprocess.run([str(LSREGISTER), "-u", str(APP)], capture_output=True)
    if log.returncode:
        errors = [line for line in log.stdout.splitlines() if "error:" in line]
        sys.exit("\n".join(errors) or log.stdout[-3000:] + log.stderr[-3000:])


def cases() -> list[Case]:
    """One full session per skin, plus the skin-independent cases."""
    folder = ROOT / "Calculators"
    skins = sorted(p for p in folder.iterdir() if p.suffix.lower() == ".kml")
    if not skins:
        sys.exit(f"no skins in {folder}")
    bundled = "{app}/Contents/Resources/Calculators/"
    first = bundled + skins[0].name
    state = "{home}/Library/Application Support/Emu48/States/state.e48"
    return [
        *(Case(skin.name, [Launch("session", bundled + skin.name)]) for skin in skins),
        Case("close", [Launch("close", first)]),
        Case("typing while the app stalls", [Launch("typing", first, stalls=True)]),
        # One case, because macOS keeps one list of recent documents per app.
        Case("save and restore", [
            Launch("save"), Launch("resume"), Launch("resumed"),
            Launch("closebutton"), Launch("resumed"),
            Launch("blank", first), Launch("resumed", state),
            Launch("second", first),
        ]),
    ]


def stall(process: subprocess.Popen[str]) -> None:
    """Suspend the app for longer than a key press, again and again until it ends."""
    while process.poll() is None:
        time.sleep(random.uniform(0.05, 0.3))
        process.send_signal(signal.SIGSTOP)
        time.sleep(STALL_SECONDS)
        process.send_signal(signal.SIGCONT)


def run_launch(launch: Launch, home: Path) -> list[str]:
    """Run the app once and return its check lines."""
    command = [str(APP / "Contents/MacOS/Emu48")]
    if launch.document:
        command.append(launch.document.format(app=APP, home=home))
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), EMU48_SELFTEST_SCENARIO=launch.scenario)
    process = subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if launch.stalls:
        threading.Thread(target=stall, args=(process,), daemon=True).start()
    try:
        output, _ = process.communicate(timeout=RUN_TIMEOUT)
        timed_out = False
    except subprocess.TimeoutExpired:
        process.kill()
        output, _ = process.communicate()
        timed_out = True

    lines = [line for line in output.splitlines() if line.startswith(("PASS", "FAIL"))]
    if timed_out:
        lines.append(f"FAIL {launch.scenario}: app still running after {RUN_TIMEOUT} s")
    elif process.returncode < 0:
        lines.append(f"FAIL {launch.scenario}: app crashed ({signal.Signals(-process.returncode).name})")
    elif "DONE" not in output:
        lines.append(f"FAIL {launch.scenario}: app quit before the test finished")
    return lines


def run_case(case: Case) -> Result:
    """Run a case in a fresh home folder, stopping at the first failing launch."""
    lines: list[str] = []
    with tempfile.TemporaryDirectory(prefix="emu48-selftest-") as folder:
        home = Path(folder)
        (home / "Library/Preferences").mkdir(parents=True)
        (home / "Library/Application Support").mkdir()
        for launch in case.launches:
            lines += run_launch(launch, home)
            if any(line.startswith("FAIL") for line in lines):
                break
    return Result(case.name, lines)


def check_app_unchanged() -> Result:
    """The app must not write into its own bundle, where the skins are."""
    verify = subprocess.run(["codesign", "--verify", "--deep", str(APP)], capture_output=True, text=True)
    detail = " ".join(verify.stderr.split())
    return Result("app bundle", ["PASS unchanged" if verify.returncode == 0 else f"FAIL unchanged: {detail}"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("-v", "--verbose", action="store_true", help="also list passed checks")
    parser.add_argument("--no-build", action="store_true", help="use the existing test build")
    args = parser.parse_args()

    if not args.no_build:
        build()
    with ThreadPoolExecutor(PARALLEL_RUNS) as pool:
        results = list(pool.map(run_case, cases()))
    results.append(check_app_unchanged())

    for result in results:
        passed = len(result.lines) - len(result.failures)
        print(f"{'FAIL' if result.failures else 'ok  '} {result.name} ({passed}/{len(result.lines)} checks)")
        for line in result.lines if args.verbose else result.failures:
            print(f"       {line}")
    return 1 if any(result.failures for result in results) else 0


if __name__ == "__main__":
    sys.exit(main())
