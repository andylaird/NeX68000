"""Next build: diskemu (the D88 floppy emulator plus the SASI/SxSI hard disks and battery-SRAM load/save) without
the D88 floppy path. The Next build uses the XDF/DIM floppy path (disk_mode = '1'), so the D88 emulator only idles;
making its image load/save states unreachable lets synthesis remove it while SASI/SxSI and SRAM keep working.

Usage: python -I next/tools/patch_diskemu_nod88.py <upstream rtl/diskemu/diskemu.vhd> <output .vhd>
"""
import sys
from pathlib import Path

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
text = src.read_text(encoding="latin-1")
for cond in ("fdload(0)='1'", "fdload(1)='1'", "fdstore(0)='1' and fdc_indiskb(0)='1'",
             "fdstore(1)='1' and fdc_indiskb(1)='1'"):
    old = f"elsif({cond})then"
    if text.count(old) != 1:
        raise SystemExit(f"expected one '{old}'")
    text = text.replace(old, f"elsif(false and {cond})then   -- Next: no D88 path")
dst.write_text(text, encoding="latin-1")
print(f"wrote {dst}")
