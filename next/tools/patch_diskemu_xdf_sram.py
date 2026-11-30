"""Next build: the battery SRAM's load from the card before the 68000 starts (rtl/diskemu_xdf/diskemu_misterFDC.vhd).

The SRAM controller (sramcont, which moves the battery SRAM to and from MiSTer's disk slot 3) is reset with the CPU
(prstn = the CPU's reset). On MiSTer the SRAM is loaded from the OSD with the machine running; on the Next the disk
controller loads it at start-up, while the 68000 is still held in reset (so the IPL reads the saved settings). Here
sramcont is reset with the disk emulation instead (srstn, X68K_top's dem_rstn: the PLL and the power, which stays on
while the core is held), as the emulator's own request logic already is.

Usage: python -I next/tools/patch_diskemu_xdf_sram.py IN_FILE OUT_FILE   (diskemu_misterFDC.vhd)
"""
import sys
from pathlib import Path

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
t = src.read_text(encoding="latin-1")              # byte for byte (upstream comments may be Shift-JIS)
old = "\t\tram_q_b\t\t\t=>sram_ram_q_b,\n\n\t\tclk\t\t=>sclk,\n\t\trstn\t\t=>prstn\n\t);"
new = "\t\tram_q_b\t\t\t=>sram_ram_q_b,\n\n\t\tclk\t\t=>sclk,\n\t\trstn\t\t=>srstn\t-- Next: with the disk emulation, not the CPU\n\t);"
if t.count(old) != 1:
    raise SystemExit(f"patch_diskemu_xdf_sram: sramcont's reset not found once in {src}")
dst.parent.mkdir(parents=True, exist_ok=True)
dst.write_bytes(t.replace(old, new).encode("latin-1"))
print(f"wrote {dst}")
