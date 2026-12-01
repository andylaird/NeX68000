"""Assemble a release of the X68000 core for the ZX Spectrum Next: this port's sources (not the upstream core), the
licence and credits, and a ready-to-copy MACHINES/X68000 folder with the bitstream. No ROMs.

Usage: python next/tools/make_release.py --bit core3.bit [--out DIR] [--rom-check DIR] [--nxi-image PNG]
  --bit        the bitstream to release (a tested build, e.g. next/build/bits/core3_release_8_midi_opts_43.bit)
  --out        default release/X68000-Next-<version> under the project (replaced if it exists), and a .zip of it
  --rom-check  a folder of X68000 ROM files (IPL, CG, boot.rom) to prove absent: every file in the release and every
               memory image the build put into the bitstream is searched for pieces of them
  --nxi-image  the machine's picture (a transparent PNG) that make_nxi.py turns into MACHINES/X68000/core.nxi, the
               picture the firmware shows for the core (default image/image.png)

The release's text files (README.md, BUILDING.md, CREDITS.md, CHANGELOG.md, .gitignore) are kept in next/release/;
LICENSE is the GPL-3.0 text from the upstream core. The FDD / HDD image folders are left empty: the Next's file
selector lists every file in them, so a note there would be offered as a disk image. The zip keeps them as folders.
"""
import argparse
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

NEXT = Path(__file__).resolve().parent.parent
PROJ = NEXT.parent
VERSION = "1.2"

# what goes in: (glob relative to the project, recursive)
SOURCES = [
    "next/rtl/**/*.sv",
    "next/fw/*.c", "next/fw/*.S", "next/fw/*.ld", "next/fw/*.sh",
    "next/tools/*.py",
    "next/vivado/build.tcl", "next/vivado/*.xdc",
    "next/sim/**/*.sv", "next/sim/**/*.ps1", "next/sim/**/*.py", "next/sim/**/*.tcl",
    "next/synth_mem.tcl",
    "next/hw/midi_adapter/README.md", "next/hw/midi_adapter/make_board.py", "next/hw/midi_adapter/bom.csv",
    "next/hw/midi_adapter/*.png", "next/hw/midi_adapter/*.zip", "next/hw/midi_adapter/gerbers/*",
    "next/release/*",
    "synth/tools/prepare.py", "synth/compat/*",
]
TOP = {"README.md": "next/release/README.md", "BUILDING.md": "next/release/BUILDING.md",
       "CREDITS.md": "next/release/CREDITS.md", "CHANGELOG.md": "next/release/CHANGELOG.md",
       ".gitignore": "next/release/gitignore", "LICENSE": "upstream/LICENSE"}


def rom_pieces(folder):
    """64-byte pieces of each ROM (skipping blank ones), in both byte orders."""
    pieces = []
    for f in sorted(Path(folder).rglob("*")):
        if not f.is_file():
            continue
        d = f.read_bytes()
        sw = bytearray(len(d) & ~1)
        sw[0::2], sw[1::2] = d[1:len(sw):2], d[0:len(sw):2]
        for data in (d, bytes(sw)):
            for off in range(0, len(data) - 64, max(64, len(data) // 400)):
                p = data[off:off + 64]
                if len(set(p)) > 8:
                    pieces.append((f.name, off, p))
    return pieces


def mem_images():
    """The memory images the build put into the bitstream, as bytes (both byte orders of their words)."""
    out = []
    for f in list((PROJ / "synth" / "build" / "mem").glob("*")) + list((NEXT / "build" / "fw").glob("*.hex")):
        words = []
        try:
            for tok in f.read_text(encoding="latin-1").split():
                words.append(int(tok, 16))
        except ValueError:
            continue
        if not words:
            continue
        width = max(1, (max(words).bit_length() + 7) // 8)
        out.append((f.name, b"".join(w.to_bytes(width, "big") for w in words)))
        out.append((f.name, b"".join(w.to_bytes(width, "little") for w in words)))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bit", type=Path, required=True)
    ap.add_argument("--out", type=Path, default=PROJ / "release" / f"X68000-Next-{VERSION.replace(' ', '-')}")
    ap.add_argument("--rom-check", type=Path)
    ap.add_argument("--nxi-image", type=Path, default=PROJ / "image" / "image.png")
    args = ap.parse_args()
    out = args.out
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)

    n = 0
    for pat in SOURCES:
        for src in sorted(PROJ.glob(pat)):
            if src.is_file() and "build" not in src.relative_to(PROJ).parts[:2] and "__pycache__" not in src.parts:
                dst = out / src.relative_to(PROJ)
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src, dst)
                n += 1
    for name, src in TOP.items():
        shutil.copyfile(PROJ / src, out / name)
    (out / "VERSION").write_text(VERSION + "\n", encoding="ascii", newline="\n")

    m = out / "MACHINES" / "X68000"
    m.mkdir(parents=True)
    shutil.copyfile(args.bit, m / "core3.bit")
    subprocess.run([sys.executable, "-I", str(NEXT / "tools" / "make_card.py"), "--new-cfg",
                    "--out", str(m)], check=True)
    # not -I: make_nxi.py needs Pillow and numpy, which may be in the user's site-packages
    subprocess.run([sys.executable, str(NEXT / "tools" / "make_nxi.py"), str(args.nxi_image),
                    "--out", str(m / "core.nxi")], check=True)
    print(f"copied {n} source files")

    # ---- no ROMs
    files = [f for f in out.rglob("*") if f.is_file()]
    bad = [f for f in files if f.suffix.upper() in (".BIN", ".ROM") or
           (f.suffix.upper() == ".DAT" and f.name.upper() != "SRAM.DAT")]
    if bad:
        raise SystemExit(f"ROM-like files in the release: {bad}")
    big = [f for f in files if f.stat().st_size > 1_000_000 and f.name != "core3.bit"]
    if big:
        raise SystemExit(f"unexpectedly large files: {big}")
    if args.rom_check:
        pieces = rom_pieces(args.rom_check)
        hay = [(str(f.relative_to(out)), f.read_bytes()) for f in files] + mem_images()
        hits = [(name, rn, off) for name, data in hay for rn, off, p in pieces if p in data]
        if hits:
            raise SystemExit(f"ROM content found: {hits[:10]}")
        print(f"ROM check: {len(pieces)} pieces of {args.rom_check}'s files, none in the release's {len(files)} files "
              f"or the bitstream's {len(mem_images()) // 2} memory images")

    zpath = out.parent / (out.name + ".zip")
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(out.rglob("*")):
            if f.is_file() or (f.is_dir() and not any(f.iterdir())):     # files, and empty folders (FDD, HDD)
                z.write(f, f"{out.name}/{f.relative_to(out).as_posix()}")
    print(f"wrote {out} and {zpath.name}")


if __name__ == "__main__":
    main()
