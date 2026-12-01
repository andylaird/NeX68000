"""Make the SD-card folder for the X68000 core: core.cfg, SRAM.DAT, the FDD / HDD folders, and (optionally) the ROMs.

The ROMs need no conversion: copy the X68000's IPL and CG ROM dumps into the folder as IPLROM.DAT and CGROM.DAT.
The Next's firmware (core.cfg resource=FILE,PAGE) loads each into SRAM from 16 KB page PAGE, putting file byte 2n in
the low byte of SRAM word n (the opposite of the 68000's order); the memory system swaps the bytes of the
X68000's reads from the ROM areas back (x68k_sram_mem). SRAM map (docs/x68000-next-memory-subsystem.md, section 4):
  CG ROM   X68000 F00000-FBFFFF, 768 KB  -> SRAM pages 192-239   (CGROM.DAT)
  IPL ROM  X68000 FE0000-FFFFFF, 128 KB  -> SRAM pages 240-247   (IPLROM.DAT)
The SCSI ROM area between them (FC0000-FDFFFF) is not stored.

SRAM.DAT: the battery SRAM's image (16 KB, the X68000's bytes ED0000-ED3FFF in order), which the disk controller loads
at start-up and saves when the X68000 writes its SRAM. Written with the core's defaults (synth/build/mem/sramdefault.mem,
made by the build) only if there isn't one: it holds the machine's settings once in use. core.cfg is also written only
if there isn't one (it holds the user's settings), unless --new-cfg.

Usage: python next/tools/make_card.py [--ipl FILE --cg FILE] [--out DIR] [--new-cfg]
  --ipl      the 128 KB IPL ROM, as dumped: checked and copied as IPLROM.DAT (for a dump with another name)
  --cg       the 768 KB CG (font) ROM: checked and copied as CGROM.DAT
  --out      the SD card's /MACHINES/X68000 folder (default next/build/card/machines/x68000, where the build writes
             core3.bit)
  --new-cfg  write core.cfg even if there is one
Without --ipl / --cg, only core.cfg, SRAM.DAT and the folders (a release package: no ROMs in it).
The ROM files are the user's own and stay on their machine; nothing here distributes them.
"""
import argparse
import shutil
import struct
from pathlib import Path

NEXT = Path(__file__).resolve().parent.parent
VERSION = "1.2"
CG_SIZE, IPL_SIZE = 0xC0000, 0x20000
CG_PAGE, IPL_PAGE = 192, 240


def check_ipl(ipl):
    # the CPU's reset vector is fetched from FF0000 (the IPL's second half): initial SSP, then the start address
    ssp, pc = struct.unpack(">II", ipl[0x10000:0x10008])
    if not 0xFE0000 <= pc <= 0xFFFFFF:
        raise SystemExit(f"IPL ROM: reset vector PC {pc:#x} is not in FE0000-FFFFFF; is this an X68000 IPL ROM, "
                         "as dumped?")
    print(f"IPL ROM: reset SSP {ssp:#x}, PC {pc:#x}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ipl", type=Path)
    ap.add_argument("--cg", type=Path)
    ap.add_argument("--out", type=Path, default=NEXT / "build" / "card" / "machines" / "x68000")
    ap.add_argument("--new-cfg", action="store_true")
    args = ap.parse_args()

    if bool(args.ipl) != bool(args.cg):
        raise SystemExit("give both ROMs (--ipl and --cg), or neither")
    args.out.mkdir(parents=True, exist_ok=True)
    if args.ipl:
        ipl, cg = args.ipl.read_bytes(), args.cg.read_bytes()
        if len(ipl) != IPL_SIZE:
            raise SystemExit(f"{args.ipl}: {len(ipl)} bytes, expected {IPL_SIZE} (128 KB)")
        if len(cg) != CG_SIZE:
            raise SystemExit(f"{args.cg}: {len(cg)} bytes, expected {CG_SIZE} (768 KB)")
        check_ipl(ipl)
        shutil.copyfile(args.ipl, args.out / "IPLROM.DAT")
        shutil.copyfile(args.cg, args.out / "CGROM.DAT")
        print("copied IPLROM.DAT, CGROM.DAT")

    cfg = [f"name=Sharp X68000 {VERSION}",
           "; the X68000's ROMs, as dumped (CG: 768 KB, IPL: 128 KB)",
           f"resource=CGROM.DAT,{CG_PAGE}",
           f"resource=IPLROM.DAT,{IPL_PAGE}",
           # disk images (docs/x68000-next-disks.md): the picker writes the chosen 8.3 names to page 249 (flag 2: don't
           # load); the disk controller finds them on the card. Each picker is optional (SPACE skips it).
           "; disk images: XDF / DIM floppies in FDD/; an HDS (SCSI) and/or an HDF (SASI) hard disk in HDD/",
           "; (16 / 32 fragments at most)",
           "userfile=FDD,floppy disk 0,249,2,0",
           "userfile=FDD,floppy disk 1,249,2,16",
           "userfile=HDD,SCSI hard disk,249,2,32",
           "userfile=HDD,SASI hard disk,249,2,48",
           "config=248,0",
           "; HDMI: hdmi=dvi for picture only (a DVI monitor shows HDMI's sound packets as noise), hdmi=hdmi for picture",
           "; and sound. Without either line the Next's own HDMISound setting (CONFIG.INI hdmisound) decides.",
           ";hdmi=dvi",
           "; MIDI out on the expansion connector (the MIDI board; off unless midi=on): see the README, section 9",
           ";midi=on",
           "; CPU turbo: the 68000 at 20 MHz instead of 10 (off unless turbo=on; some games run too fast)",
           ";turbo=on"]
    for d in ("FDD", "HDD"):
        (args.out / d).mkdir(exist_ok=True)
    sram = args.out / "SRAM.DAT"
    if not sram.exists():
        mem = NEXT.parent / "synth" / "build" / "mem" / "sramdefault.mem"
        if mem.exists():
            words = [int(w, 16) for w in mem.read_text().split()]
            data = b"".join(bytes([w & 0xFF, w >> 8]) for w in words)   # each word holds a byte pair swapped
            if len(data) != 16384 or data[:8] != b"\x82w68000W":
                raise SystemExit(f"{mem}: not the battery SRAM's defaults (run the build first)")
            sram.write_bytes(data)
            print("wrote SRAM.DAT (the defaults)")
        else:
            print("no SRAM.DAT: copy the release's MACHINES/X68000/SRAM.DAT (or build the core first)")
    if args.new_cfg or not (args.out / "core.cfg").exists():
        (args.out / "core.cfg").write_text("\n".join(cfg) + "\n", newline="\n")
        print("wrote core.cfg")
    else:
        print("kept the existing core.cfg (--new-cfg replaces it)")
    print(f"{args.out}: " + ", ".join(p.name for p in sorted(args.out.iterdir())))


if __name__ == "__main__":
    main()
