#!/usr/bin/env python3
"""Build and run emu48's in-app self test (see macosx/SelfTest.m).

Every skin in Calculators/ is tested; there is no list to maintain. It needs
the calculator's ROM in that folder, see Calculators/README.md. The test
build has its own bundle id and each run its own home folder, so the installed
app, its preferences and saved calculators are not touched. It runs in the
background: silent, with invisible windows, without a Dock icon or the focus.
"""

import argparse
import fcntl
import os
import plistlib
import pty
import random
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time
import tty
import zipfile
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field, replace
from enum import Enum, auto
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "Tools"))
from otherfiles import m48_file, windows_file  # noqa: E402
from xcode import ROOT, app_path, build  # noqa: E402

DERIVED_DATA = Path.home() / "Library/Caches/emu48-selftest"
APP = app_path(DERIVED_DATA)
APP_WITHOUT_ROM = DERIVED_DATA / "without-rom/Emu48.app"
BUNDLE_ID = "io.github.morg42.emu48.selftest"
INFO_PLIST = DERIVED_DATA / "SelfTest-Info.plist"
TEST_BUILD = (
    f"INFOPLIST_FILE={INFO_PLIST}",
    f"PRODUCT_BUNDLE_IDENTIFIER={BUNDLE_ID}",
    "GCC_PREPROCESSOR_DEFINITIONS=$(inherited) EMU48_SELFTEST=1",
)
RUN_TIMEOUT = 90
NOISE_INTERVAL = 2503                   # bytes from one damaged byte to the next
PARALLEL_RUNS = 8
STALL_SECONDS = 0.08
SKINS = ROOT / "Calculators"
ROM = SKINS / "ROM.48G"


class Plug(Enum):
    """What can happen to the converter at the serial port."""

    PULLED = auto()
    REPLACED = auto()   # pulled and plugged in again: a new device with the same name


class Cable(Enum):
    """The quality of the serial cable between the app's calculator and the app's Mac side."""

    GOOD = auto()
    NOISY = auto()


@dataclass
class Launch:
    """One start of the test app; without a document it opens what a user would see.

    settings override the app's preferences for this start only. prepare changes
    the home folder before; its AssertionError is a failed check. With an answer
    the app gets a serial port: it is called with received bytes until it returns
    some to send back, or what happens to the port. A partner runs at the same time
    in a home folder of its own, with a serial cable between both. With a cable, the app itself is at both
    ends: its calculator, and the port in the setting TransferPort.
    """

    scenario: str
    document: str | None = None
    stalls: bool = False
    settings: dict[str, str] = field(default_factory=dict)
    prepare: Callable[[Path], None] | None = None
    answer: Callable[[bytes], bytes | Plug] | None = None
    partner: "Launch | None" = None
    cable: "Cable | None" = None


@dataclass
class Case:
    """Launches that share one home folder and run in sequence.

    Only one case may reopen the calculator used last: the app remembers it in
    its preferences, which all homes share. prepare fills the home folder.
    app is the copy of the test app to start. A case that changes settings runs
    after the others, which would be affected.
    """

    name: str
    launches: list[Launch]
    reopens: bool = False
    prepare: Callable[[Path], None] | None = None
    app: Path = APP
    changes_settings: bool = False


@dataclass
class Result:
    """Outcome of a case: the app's check lines plus failures seen from outside."""

    name: str
    lines: list[str]

    @property
    def failures(self) -> list[str]:
        return [line for line in self.lines if line.startswith("FAIL")]


def add_own_skins(home: Path) -> None:
    """Skins without a ROM next to them; they differ only in the ROM they name.

    An empty patch file next to them leaves the ROM's own beep routine in place.

    shared.kml uses the app's ROM, own.kml a packed one in the user's calculator
    folder and swapped.kml one packed the other way round. The ROM of missing.kml
    does not exist and that of broken.kml is none. renamed.kml has another name
    for the app's ROM.
    """
    folder = home / "skins"
    folder.mkdir()
    for name in ("JEMAC.BMP", "KEYBOARD.KMI"):
        shutil.copy(SKINS / name, folder)
    script = (SKINS / "JEMAC.KML").read_text("latin-1")
    for skin, rom in (("shared", ROM.name), ("own", "OWN.48G"), ("swapped", "SWAPPED.48G"), ("renamed", "GX-R.48G"), ("missing", "MISSING.ROM"), ("broken", "BROKEN.48G")):
        (folder / f"{skin}.kml").write_text(script.replace(ROM.name, rom), "latin-1")
    (folder / "BEEP.48").write_text("; no patch\n")
    calculators = home / "Library/Application Support/Emu48/Calculators"
    calculators.mkdir(parents=True)
    nibbles = ROM.read_bytes()
    packed = bytes(low | high << 4 for low, high in zip(nibbles[::2], nibbles[1::2]))
    (calculators / "OWN.48G").write_bytes(packed)
    (calculators / "SWAPPED.48G").write_bytes(bytes(byte << 4 & 0xF0 | byte >> 4 for byte in packed))
    (calculators / "BROKEN.48G").write_bytes(packed[:-1000])


def add_skins_to_import(home: Path) -> None:
    """A folder and an archive to import: one good skin each, and four that cannot be used."""
    script = (SKINS / "JEMAC.KML").read_text("latin-1")
    picture = (SKINS / "JEMAC.BMP").read_bytes()
    folder = home / "import"
    skins = {
        "sub/Good One": script.replace("jemac.bmp", "Picture.bmp"),
        "sub/Other Model": script.replace('Model  "G"', 'Model  "S"'),
        "sub/No Picture": script.replace("jemac.bmp", "nopicture.bmp"),
        "sub/Outside": script.replace("jemac.bmp", "../outside.bmp"),
        "Google Earth": '<?xml version="1.0"?><kml></kml>',
    }
    (folder / "sub").mkdir(parents=True)
    for name, text in skins.items():
        assert name == "Google Earth" or text != script, name
        (folder / f"{name}.kml").write_text(text, "latin-1")
    for name in ("sub/Picture.bmp", "outside.bmp"):
        (folder / name).write_bytes(picture)
    (folder / "sub/unrelated.txt").write_text("not part of the skin")
    with zipfile.ZipFile(home / "import.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("any folder/Zipped.kml", skins["sub/Good One"].encode("latin-1"))
        archive.writestr("any folder/Picture.bmp", picture)


def add_cards_to_import(home: Path) -> None:
    """A document of the emulator m48 with two cards, one cut short, and a packed card image."""
    def nibbles(kilobytes: int, offset: int) -> bytes:
        return bytes((i * 7 + i // 256 + offset) & 0xF for i in range(kilobytes * 2048))

    skin = b"Skins/HP48G/Test.xml"
    chipset = struct.pack("<iiIII", 0, ord("G"), 128, 128, 256 * 2048).ljust(8632, b"\0")
    document = b"".join((
        b"m48 Document 1\xfe\0", struct.pack("<I", len(skin)), skin, struct.pack("<I", len(chipset)), chipset,
        bytes(128 * 2048), nibbles(128, 0), nibbles(256, 1),
    ))
    card = nibbles(32, 0)
    folder = home / "cards"
    folder.mkdir()
    (folder / "old.m48").write_bytes(document)
    (folder / "short.m48").write_bytes(document[:-1])
    (folder / "packed.bin").write_bytes(bytes(low | high << 4 for low, high in zip(card[::2], card[1::2])))


def write_foreign_files(home: Path) -> None:
    """The calculator in state.e48 as saved by other emulators."""
    state = home / "Library/Application Support/Emu48/States/state.e48"
    (home / "windows.e48").write_bytes(windows_file(state))
    (home / "old.m48").write_bytes(m48_file(state, bytes(i % 7 for i in range(128 * 2048))))
    for name in ("windows.e48", "old.m48"):
        (home / f"{name}.copy").write_bytes((home / name).read_bytes())


def check_foreign_files(home: Path) -> None:
    """The app must not save into files of other emulators, but into a new one."""
    for name in ("windows.e48", "old.m48"):
        assert (home / name).read_bytes() == (home / f"{name}.copy").read_bytes(), f"{name} was changed"
    assert (home / "Library/Application Support/Emu48/States/state 2.e48").exists(), "no new file was saved"


def cases() -> list[Case]:
    """One full session per skin, plus the skin-independent cases."""
    skins = sorted(p for p in SKINS.iterdir() if p.suffix.lower() == ".kml")
    if not skins:
        sys.exit(f"no skins in {SKINS}")
    bundled = "{app}/Contents/Resources/Calculators/"
    first = bundled + skins[0].name
    often = {"AutoSaveInterval": "0.4"}
    state = "{home}/Library/Application Support/Emu48/States/state.e48"
    return [
        *(Case(skin.name, [Launch("session", bundled + skin.name)]) for skin in skins),
        Case("close", [Launch("close", first)]),
        Case("typing while the app stalls", [Launch("typing", first, stalls=True)]),
        Case("typing while saving", [Launch("typing", first, stalls=True, settings=often)]),
        Case("key held while saving", [Launch("held", first, settings=often), Launch("released", state)]),
        Case("CPU instructions", [Launch("cpu", first)]),
        Case("ON key", [Launch("onkey", first), Launch("onkey", first, stalls=True)]),
        Case("sound", [Launch("sound", first)]),
        Case("sound of the original ROM", [Launch("sound", "{home}/skins/shared.kml")], prepare=add_own_skins),
        Case("copy and paste", [Launch("clipboard", first)]),
        Case("card import", [Launch("cardimport", first)], prepare=add_cards_to_import, changes_settings=True),
        Case("files of other emulators", [
            Launch("save", first), Launch("foreign", "{home}/windows.e48", prepare=write_foreign_files),
            Launch("restore", prepare=check_foreign_files),
            Launch("foreigncard", "{home}/old.m48"), Launch("restore", prepare=check_foreign_files),
        ], changes_settings=True),
        Case("memory card", [Launch("card", first), Launch("cardagain")], changes_settings=True),
        Case("printer", [Launch("print", first)]),
        Case("low battery", [Launch("battery", first)]),
        Case("serial port", [
            Launch("serial", first, answer=lambda received: received[::-1] if received.endswith(b"HP 48") else b""),
            Launch("unplugged", first, answer=lambda received: Plug.PULLED if received.endswith(b"HP 48") else b""),
            Launch("replugged", first, answer=lambda received: (
                received[::-1] if received.endswith(b"Back on an HP 48") else Plug.REPLACED if received.endswith(b"HP 48") else b""
            )),
            Launch("kermitsend", first, partner=Launch("kermitreceive", first)),
        ]),
        Case("transfer with a calculator", [Launch("transfer", first, cable=Cable.GOOD)]),
        Case("transfer over a noisy cable", [Launch("transfer", first, cable=Cable.NOISY)]),
        Case("transfer with the emulated calculator", [Launch("emulatedplace", first)]),
        Case("transfer between calculators", [Launch("emulatortoserver", first, partner=Launch("server", first))]),
        Case("port lent to the Mac", [Launch("lendport", first, cable=Cable.GOOD)]),
        Case("transfer window", [Launch("transferwindow", first, cable=Cable.GOOD)]),
        Case("no saving on exit", [Launch("unsaved", first, settings={**often, "AutoSaveOnExit": "NO"})]),
        Case("skins without a ROM", [
            Launch("badskin", "{home}/skins/shared.kml"), Launch("typing", "{home}/skins/own.kml"),
            Launch("typing", "{home}/skins/swapped.kml"), Launch("close", "{home}/skins/renamed.kml"),
            Launch("norom", "{home}/skins/missing.kml"), Launch("badrom", "{home}/skins/broken.kml"),
        ], prepare=add_own_skins),
        Case("skin import", [Launch("import", first), Launch("imported")], prepare=add_skins_to_import),
        Case("first start of a download", [Launch("firststart"), Launch("firststart")], app=APP_WITHOUT_ROM),
        Case("save and restore", [
            Launch("save"), Launch("resume"), Launch("resumed"),
            Launch("closebutton"), Launch("resumed"),
            Launch("blank", first), Launch("resumed", state),
            Launch("second", first),
            Launch("autosave", first, settings=often), Launch("restore"),
        ], reopens=True),
    ]


def stall(process: subprocess.Popen[str]) -> None:
    """Suspend the app for longer than a key press, again and again until it ends."""
    while process.poll() is None:
        time.sleep(random.uniform(0.05, 0.3))
        process.send_signal(signal.SIGSTOP)
        time.sleep(STALL_SECONDS)
        process.send_signal(signal.SIGCONT)


class SerialLine:
    """Pseudo terminals that the app can open like a serial port, and what is behind them.

    The app gets the names of links in folder, which stay the same when a port is replaced.
    """

    def __init__(self, ports: int, folder: Path) -> None:
        self.names = [str(folder / f"cu.port{number}") for number in range(ports)]
        self.masters: list[int] = []
        self.slaves: list[int] = []     # kept open, or the line would hang up between two programs
        self.ended = threading.Event()
        for name in self.names:
            self.plug(name)

    def plug(self, name: str) -> None:
        """Add a port and let name lead to it."""
        master, slave = pty.openpty()
        tty.setraw(slave)
        self.masters.append(master)
        self.slaves.append(slave)
        Path(name).unlink(missing_ok=True)
        Path(name).symlink_to(os.ttyname(slave))

    def pull(self) -> None:
        """Hang up all ports, like converters that are pulled out."""
        while self.masters:
            os.close(self.masters.pop())

    def connect(self, cable: Cable = Cable.GOOD) -> None:
        """Pass on everything between two ports, like a cable."""
        first, second = self.masters
        passed = 0
        while not self.ended.is_set():
            for port in select.select([first, second], [], [], 0.05)[0]:
                data = bytearray(os.read(port, 1024))
                if cable is Cable.NOISY:
                    for i in range(-passed % NOISE_INTERVAL, len(data), NOISE_INTERVAL):
                        data[i] ^= 1
                passed += len(data)
                os.write(second if port == first else first, data)

    def answer(self, reply: Callable[[bytes], bytes | Plug]) -> None:
        """Do what reply returns for all bytes received since the last answer."""
        received = b""
        while not self.ended.is_set():
            if select.select(self.masters, [], [], 0.05)[0]:
                received += os.read(self.masters[0], 1024)
                answer = reply(received)
                if isinstance(answer, Plug):
                    self.pull()
                    if answer is Plug.REPLACED:
                        self.plug(self.names[0])
                elif answer:
                    os.write(self.masters[0], answer)
                if answer:
                    received = b""

    def close(self) -> None:
        self.ended.set()
        self.pull()
        for port in self.slaves:
            os.close(port)


def run_with_serial_line(launch: Launch, home: Path) -> list[str]:
    """Run the app, and its partner, with something at the other end of the serial port."""
    apps = [launch, launch.partner] if launch.partner else [launch]
    line = SerialLine(2 if launch.cable else len(apps), home)
    is_connected = launch.partner or launch.cable
    behind = threading.Thread(
        target=(lambda: line.connect(launch.cable or Cable.GOOD)) if is_connected else (lambda: line.answer(launch.answer)), daemon=True
    )
    behind.start()
    try:
        with ThreadPoolExecutor(len(apps)) as pool, tempfile.TemporaryDirectory(prefix="emu48-selftest-") as other_home:
            jobs = []
            for app, name, folder in zip(apps, line.names, (home, Path(other_home))):
                (folder / "Library/Application Support").mkdir(parents=True, exist_ok=True)
                ports = {"SerialPort": name, "TransferPort": line.names[-1]} if launch.cable else {"SerialPort": name}
                connected = replace(app, settings={**app.settings, **ports}, answer=None, partner=None, cable=None)
                jobs.append(pool.submit(run_launch, connected, folder))
            return [result for job in jobs for result in job.result()]
    finally:
        line.ended.set()
        behind.join()
        line.close()


def run_launch(launch: Launch, home: Path, reopens: bool = False, app: Path = APP) -> list[str]:
    """Run the app once and return its check lines."""
    if launch.answer or launch.partner or launch.cable:
        return run_with_serial_line(launch, home)
    command = [str(app / "Contents/MacOS/Emu48")]
    if launch.document:
        command.append(launch.document.format(app=app, home=home))
    for name, value in launch.settings.items():
        command += [f"-{name}", value]
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), EMU48_SELFTEST_SCENARIO=launch.scenario, EMU48_SELFTEST_ROM=str(ROM))
    if not reopens:
        env["EMU48_SELFTEST_FORGET"] = "1"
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
        if case.prepare:
            case.prepare(home)
        for launch in case.launches:
            try:
                if launch.prepare:
                    launch.prepare(home)
            except AssertionError as error:
                lines.append(f"FAIL {launch.scenario}: {error}")
                break
            lines += run_launch(launch, home, case.reopens, case.app)
            if any(line.startswith("FAIL") for line in lines):
                break
    return Result(case.name, lines)


def run_settings_case(case: Case) -> Result:
    """Run a case without a card in the settings before and after it."""
    def forget_card() -> None:
        for setting in ("Port2Filename", "Port2Writeable"):
            subprocess.run(["defaults", "delete", BUNDLE_ID, setting], capture_output=True)

    forget_card()
    try:
        return run_case(case)
    finally:
        forget_card()


def check_app_unchanged() -> Result:
    """The app must not write into its own bundle, where the skins are."""
    verify = subprocess.run(["codesign", "--verify", "--deep", str(APP)], capture_output=True, text=True)
    detail = " ".join(verify.stderr.split())
    return Result("app bundle", ["PASS unchanged" if verify.returncode == 0 else f"FAIL unchanged: {detail}"])


def build_app() -> None:
    """Build the test app, marked as one that macOS never makes the active app."""
    info = plistlib.loads((ROOT / "macosx/Info.plist").read_bytes())
    INFO_PLIST.write_bytes(plistlib.dumps(info | {"LSBackgroundOnly": True}))
    build(DERIVED_DATA, *TEST_BUILD)
    shutil.rmtree(APP_WITHOUT_ROM, ignore_errors=True)
    shutil.copytree(APP, APP_WITHOUT_ROM, symlinks=True)
    (APP_WITHOUT_ROM / "Contents/Resources/Calculators" / ROM.name).unlink()
    subprocess.run(["codesign", "--force", "--sign", "-", str(APP_WITHOUT_ROM)], check=True, capture_output=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("-v", "--verbose", action="store_true", help="also list passed checks")
    parser.add_argument("--no-build", action="store_true", help="use the existing test build")
    args = parser.parse_args()

    if not ROM.exists():
        sys.exit(f"{ROM} is missing, see {SKINS / 'README.md'}")
    DERIVED_DATA.mkdir(parents=True, exist_ok=True)
    lock = open(DERIVED_DATA / "selftest.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("another self test is running")
    if not args.no_build:
        build_app()
    with ThreadPoolExecutor(PARALLEL_RUNS) as pool:
        results = list(pool.map(run_case, [case for case in cases() if not case.changes_settings]))
    results += [run_settings_case(case) for case in cases() if case.changes_settings]
    results.append(check_app_unchanged())

    for result in results:
        passed = len(result.lines) - len(result.failures)
        print(f"{'FAIL' if result.failures else 'ok  '} {result.name} ({passed}/{len(result.lines)} checks)")
        for line in result.lines if args.verbose else result.failures:
            print(f"       {line}")
    return 1 if any(result.failures for result in results) else 0


if __name__ == "__main__":
    sys.exit(main())
