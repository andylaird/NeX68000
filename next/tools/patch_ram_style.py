"""Next build: steer some of the core's memories between block RAM and LUTs (the XC7A35T is short of both).

  rtl/VIDEO/x68k_video_cdc.sv   x68k_scanline_ram (1024 x 16, VLBUF0/1) carries Intel's ramstyle = "M10K", which
                                Vivado ignores; left alone, Vivado put both in LUTRAM (704 LUTs as RAM plus their read
                                muxes). Here: ram_style = "block" (a RAMB18 each).
  rtl/SPRITE/slinebuf.vhd       the sprite unit's line buffers (512 x 8, eight of them in four 'sline's): Vivado moved
                                them between block RAM and LUTRAM from build to build (about 1,000 LUTs as LUTRAM).
                                Here: ram_block_type = "M10K" (block: a RAMB18 each).
  rtl/SPRITE/sprreg.vhd         the sprite registers (eight 128 x 8 dual-clock RAMs in sprregs): Vivado moved them from
                                block RAM (6 RAMB18) to LUTRAM in release 7 (+176 LUTs). Here: ram_block_type = "M10K".
  rtl/MFP/KBIF/ktbln_m.vhd,     the keyboard converter's tables (1024 x 7 ROMs, of which the MiSTer layout's 256 are
  rtl/MFP/KBIF/ktble0_m.vhd     used): a RAMB18 each. Here: ram_block_type = "MLAB" (distributed: tens of LUTs).

The altsyncram ones go through synth/compat/altsyncram.sv, which turns ram_block_type into Vivado's ram_style.

Usage: python -I next/tools/patch_ram_style.py UPSTREAM_RTL OUT_DIR
       (writes OUT_DIR/x68k_video_cdc.sv, slinebuf.vhd, sprreg.vhd, ktbln_m.vhd, ktble0_m.vhd)
"""
import sys
from pathlib import Path

up, out = Path(sys.argv[1]), Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)


def patch(rel, old, new):
    src = up / rel
    t = src.read_text(encoding="latin-1")              # byte for byte (upstream comments may be Shift-JIS)
    if t.count(old) != 1:
        raise SystemExit(f"patch_ram_style: {old!r} not found once in {src}")
    dst = out / Path(rel).name
    dst.write_bytes(t.replace(old, new).encode("latin-1"))
    print(f"wrote {dst}")


patch("VIDEO/x68k_video_cdc.sv",
      '(* ramstyle = "M10K, no_rw_check" *) reg [15:0] mem [0:1023];',
      '(* ram_style = "block", ramstyle = "M10K, no_rw_check" *) reg [15:0] mem [0:1023];')
patch("SPRITE/slinebuf.vhd", "\tGENERIC MAP (\n", "\tGENERIC MAP (\n\t\tram_block_type => \"M10K\",\n")
patch("SPRITE/sprreg.vhd", "\tGENERIC MAP (\n", "\tGENERIC MAP (\n\t\tram_block_type => \"M10K\",\n")
patch("MFP/KBIF/ktbln_m.vhd", "\tGENERIC MAP (\n", "\tGENERIC MAP (\n\t\tram_block_type => \"MLAB\",\n")
patch("MFP/KBIF/ktble0_m.vhd", "\tGENERIC MAP (\n", "\tGENERIC MAP (\n\t\tram_block_type => \"MLAB\",\n")
