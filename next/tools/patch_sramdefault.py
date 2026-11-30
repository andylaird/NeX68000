"""Next build: the X68000's battery-backed SRAM defaults (MiSTer's rtl/diskemu/sramdefault.hex, as converted by
synth/tools/prepare.py into synth/build/mem/sramdefault.mem), set for this machine:

  ED0008 main memory size: 00200000 (2 MB; MiSTer's default says 00700000, 7 MB, and Human68k trusts it)
  ED000C ROM boot address: 00FC0000 (the standard: the SCSI ROM slot, empty here; MiSTer's default, 00FE4FFC, points
                           into the IPL ROM's built-in Human68k, so with no boot disk the IPL started that instead of
                           showing the insert-disk screen, as a real machine or an emulator with fresh SRAM does)

The image's 16-bit words hold each pair of bytes swapped (the magic "\\x82w68000W" reads "w\\x828600W0" as stored),
so a big-endian value's bytes r0 r1 r2 r3 at an even offset are stored as words "r1r0" "r3r2".

Usage: python -I next/tools/patch_sramdefault.py [synth/build/mem/sramdefault.mem]
"""
import sys
from pathlib import Path

path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2] / "synth/build/mem/sramdefault.mem"
words = path.read_text().split()


def put_long(offset, value):
    r = value.to_bytes(4, "big")
    words[offset // 2] = f"{r[1]:02x}{r[0]:02x}"
    words[offset // 2 + 1] = f"{r[3]:02x}{r[2]:02x}"


magic = b"".join(bytes([int(w, 16) & 0xFF, int(w, 16) >> 8]) for w in words[:4])
if magic != b"\x82w68000W":
    raise SystemExit(f"{path}: unexpected SRAM magic {magic!r}")
put_long(0x08, 0x00200000)
put_long(0x0C, 0x00FC0000)
path.write_text("\n".join(words) + "\n")
print(f"patched {path}: memory 2 MB, ROM boot address 00FC0000")
