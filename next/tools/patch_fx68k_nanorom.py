"""Next build: fx68k with its nanocode ROM (68 bits wide) in block RAM. Vivado otherwise builds it from LUTs (the
microcode ROM already goes to block RAM). Same contents, same registered read: one clock, no behaviour change.

Usage: python -I next/tools/patch_fx68k_nanorom.py <upstream rtl/FX68K/fx68k.sv> <output .sv>
"""
import sys
from pathlib import Path

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
text = src.read_text(encoding="latin-1")
old = "\treg [NANO_WIDTH-1:0] nRam[ NANO_DEPTH];"
if text.count(old) != 1:
    raise SystemExit("nanoRom array declaration not found")
text = text.replace(old, '\t(* rom_style = "block" *) reg [NANO_WIDTH-1:0] nRam[ NANO_DEPTH];')
dst.write_text(text, encoding="latin-1")
print(f"wrote {dst}")
