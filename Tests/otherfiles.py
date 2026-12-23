"""Rewrites a saved calculator as another emulator would save it (see MacPatch/chipsetfile.m)."""

from pathlib import Path

# Members of the CHIPSET structure: name, size, count. A size of 0 is a BOOL, -1 a pointer.
_MEMBERS = [
    ("position", 2, 2), ("type", 1, 1), ("Port0Size", 4, 1), ("Port1Size", 4, 1), ("Port2Size", 4, 1), ("pointers", -1, 3),
    ("pc, d0, d1, rstkp, rstk", 4, 12), ("registers, ST, HST, P", 1, 150), ("out, in", 2, 2), ("cpu flags", 0, 7),
    ("crc, wPort2Crc, wRomCrc", 2, 3), ("cycles, Bank_FF, FlashRomState", 4, 5), ("cards_status, IORam", 1, 65), ("IOBase", 4, 1),
    ("IOCfig", 0, 1), ("module pages", 1, 12), ("module flags", 0, 8), ("t1", 1, 1), ("t2", 4, 1), ("bShutdnWake", 0, 1),
    ("Keyboard_Row", 1, 9), ("IR15X", 2, 1), ("Keyboard_State", 4, 1), ("loffset", 2, 1), ("width to sync", 4, 4),
    ("contrast", 1, 1), ("dispon", 0, 1), ("start1 to end2", 4, 5),
]
_HEADER = [("d0size", 4, 1), ("d0memory", 1, 8192), ("d0offset, d0address", 4, 2)]


def _offsets(bool_size: int, pointer_size: int, has_header: bool) -> tuple[dict[str, tuple[int, int, int]], int]:
    """Place each member as a C compiler does: name -> (offset, size, count), and the size of the structure."""
    places, end, widest = {}, 0, 1
    for name, size, count in _MEMBERS + (_HEADER if has_header else []):
        size = {0: bool_size, -1: pointer_size}.get(size, size)
        start = -(-end // size) * size
        places[name] = (start, size, count)
        end, widest = start + size * count, max(widest, size)
    return places, -(-end // widest) * widest


_MAC, _MAC_SIZE = _offsets(1, 8, True)
_WINDOWS, _WINDOWS_SIZE = _offsets(4, 4, False)
_M48, _M48_SIZE = _offsets(1, 4, True)
assert (_MAC_SIZE, _WINDOWS_SIZE, _M48_SIZE) == (8648, 488, 8632)


def _convert(chipset: bytes, places: dict[str, tuple[int, int, int]], length: int) -> bytearray:
    result = bytearray(length)
    for name, (offset, size, count) in places.items():
        source, source_size, _ = _MAC[name]
        for i in range(count):
            value = int.from_bytes(chipset[source + i * source_size:][:source_size], "little") if name != "pointers" else 0
            result[offset + i * size:offset + (i + 1) * size] = value.to_bytes(size, "little")
    return result


def _split(state: Path) -> tuple[bytes, bytes]:
    """Chipset and memory of a calculator saved by this app."""
    data = state.read_bytes()
    start = 20 + int.from_bytes(data[16:20], "little") + 4
    assert int.from_bytes(data[start - 4:start], "little") == _MAC_SIZE
    return data[start:start + _MAC_SIZE], data[start + _MAC_SIZE:]


def _document(signature: bytes, skin: bytes, chipset: bytes, memory: bytes) -> bytes:
    return b"".join((signature, len(skin).to_bytes(4, "little"), skin, len(chipset).to_bytes(4, "little"), chipset, memory))


def _checksum(nibbles: bytes) -> int:
    """Fingerprint of a card; the calculator restarts if it finds another one."""
    crc = 0
    for nibble in nibbles:
        crc = crc >> 4 ^ ((crc ^ nibble) & 0xF) * 0x1081
    return crc


def windows_file(state: Path) -> bytes:
    """The calculator as saved by Emu48 for Windows, with a skin that only exists there."""
    chipset, memory = _split(state)
    return _document(b"Emu48 Document\xfe\0", rb"C:\Emu48\Skins\Unknown.kml", bytes(_convert(chipset, _WINDOWS, _WINDOWS_SIZE)), memory)


def m48_file(state: Path, card: bytes) -> bytes:
    """The calculator as saved by m48, with a card in port 2 given as nibbles."""
    chipset, memory = _split(state)
    converted = _convert(chipset, _M48, _M48_SIZE)
    offset, size, _ = _M48["Port2Size"]
    converted[offset:offset + size] = len(card).to_bytes(4, "little")
    offset, size, _ = _M48["crc, wPort2Crc, wRomCrc"]
    converted[offset + size:offset + 2 * size] = _checksum(card).to_bytes(2, "little")
    return _document(b"m48 Document 1\xfe\0", b"Skins/HP48G/Test.xml", bytes(converted), memory + card)
