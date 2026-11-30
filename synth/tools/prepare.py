"""Prepare a Vivado synthesis of the MiSTer X68000 core (X68K_top) for the ZX Spectrum Next KS3 (XC7A35T).

Writes into synth/build/:
  mem/*.mem                  the core's .mif / Intel .hex RAM and ROM contents, converted for $readmemh
  inc/altsyncram_initmap.svh maps each init_file string the core uses to its .mem file (included by altsyncram.sv)
  microrom.mem, nanorom.mem  fx68k's microcode, which it loads by relative path from Vivado's working directory
  sources.tcl                read_vhdl / read_verilog commands for the core's files, from the Quartus .qip lists
  x68k_next_wrap.vhd         a top level that wraps X68K_top with some of its option inputs tied (TIES below)

Usage: python -I synth/tools/prepare.py [--upstream DIR]   (default: upstream/ beside synth/)
       [--top FILE]   use FILE instead of upstream rtl/X68K_top.vhd (e.g. next/build/X68K_top.vhd, the Next variant
                      made by next/tools/make_top.py)
       [--replace REL=FILE]  read FILE instead of the upstream file REL (e.g. rtl/DMA/dma1ch.vhd=...; repeatable)
       [--add FILE]   read another source file too (repeatable; e.g. the Next memory system's .sv files)
"""
import argparse
import re
import shutil
from pathlib import Path

SYNTH = Path(__file__).resolve().parent.parent
BUILD = SYNTH / "build"

# Ports of X68K_top tied in the wrapper, so Vivado drops the logic they deselect: an input gets a constant, an
# output "open". opm_sel = '1' selects IKAOPM, the FM synth NX32 uses, and leaves JT51 unconnected.
# More with --tie, e.g. --tie disk_mode="'1'" (XDF/DIM floppy only) --tie pMidi_en="'0'" --tie pMidi_out=open.
TIES = {"opm_sel": "'1'"}

# init_file string as written in the core -> (file under upstream/, word width of the RAM's array).
# altsyncram.sv keeps the array at the RAM's wider port width; sramram's is its 16-bit port A (port B is 8-bit).
INIT_FILES = {
    "./rtl/VIDEO/font/font.mif":   ("rtl/VIDEO/font/font.mif", 8),
    "rtl/MFP/KBIF/ktble0_m.mif":   ("rtl/MFP/KBIF/ktble0_m.mif", 7),
    "rtl/MFP/KBIF/ktbln_m.mif":    ("rtl/MFP/KBIF/ktbln_m.mif", 7),
    "rtl/cycV/SRAML.mif":          ("rtl/cycV/SRAML.mif", 8),
    "rtl/cycV/SRAMU.mif":          ("rtl/cycV/SRAMU.mif", 8),
    "rtl/cycV/TPalH.mif":          ("rtl/cycV/TPalH.mif", 8),
    "rtl/cycV/TPalL.mif":          ("rtl/cycV/TPalL.mif", 8),
    "rtl/diskemu/sramdefault.hex": ("rtl/diskemu/sramdefault.hex", 16),
    "rtl/diskemu/sxsidrv.mif":     ("rtl/diskemu/sxsidrv.mif", 18),
}

# Files in the .qip lists that are not part of X68K_top: the MiSTer top (needs sys/, the MiSTer framework), and
# the MiSTer PLL (Intel-only) with its clock wrapper, both instantiated only from that top.
SKIP = {"X68000.sv", "rtl/VIDEO/pll_native.v", "rtl/VIDEO/x68k_video_clock.sv"}


def read_mif(path):
    """Altera MIF -> (word width, list of words). Handles 'a : d;', 'a : d0 d1 ...;' and '[a..b] : d;'."""
    text = re.sub(r"--[^\n]*", "", path.read_text(errors="replace"))
    hdr = dict(re.findall(r"(\w+)\s*=\s*(\w+)\s*;", text.split("CONTENT")[0]))
    width, depth = int(hdr["WIDTH"]), int(hdr["DEPTH"])
    radix = {"HEX": 16, "DEC": 10, "UNS": 10, "BIN": 2, "OCT": 8}
    ar, dr = radix[hdr.get("ADDRESS_RADIX", "HEX")], radix[hdr.get("DATA_RADIX", "HEX")]
    words = [0] * depth
    body = text.split("BEGIN", 1)[1].rsplit("END", 1)[0]
    for entry in body.split(";"):
        if ":" not in entry:
            continue
        addr, data = (s.strip() for s in entry.split(":", 1))
        values = [int(v, dr) for v in data.split()]
        m = re.fullmatch(r"\[\s*(\w+)\s*\.\.\s*(\w+)\s*\]", addr)
        if m:
            for a in range(int(m[1], ar), int(m[2], ar) + 1):
                words[a] = values[0]
        else:
            for i, v in enumerate(values):
                words[int(addr, ar) + i] = v
    return width, words


def read_intel_hex(path):
    """Quartus Intel HEX memory file -> (word width, words). Record addresses are word addresses, data MSB first."""
    words, width = {}, None
    for line in path.read_text().split():
        if not line.startswith(":"):
            continue
        n, addr, rtype = int(line[1:3], 16), int(line[3:7], 16), int(line[7:9], 16)
        if rtype != 0:
            continue
        width = width or n * 8
        words[addr] = int(line[9:9 + 2 * n], 16)
    depth = max(words) + 1
    return width, [words.get(a, 0) for a in range(depth)]


def convert_init(upstream):
    (BUILD / "mem").mkdir(parents=True, exist_ok=True)
    (BUILD / "inc").mkdir(parents=True, exist_ok=True)
    mem_lines, has_lines = [], []
    for key, (rel, narrow) in INIT_FILES.items():
        src = upstream / rel
        width, words = read_intel_hex(src) if src.suffix == ".hex" else read_mif(src)
        if width % narrow:
            raise SystemExit(f"{rel}: word width {width} is not a multiple of {narrow}")
        mask = (1 << narrow) - 1
        out = []
        for w in words:   # a wide word becomes width/narrow elements, lowest bits first (lowest narrow address)
            out += [(w >> (narrow * i)) & mask for i in range(width // narrow)]
        digits = (narrow + 3) // 4
        dst = BUILD / "mem" / (src.stem + ".mem")
        dst.write_text("\n".join(f"{v:0{digits}x}" for v in out) + "\n")
        mem_lines.append(f'  (init_file == "{key}") ? "{dst.as_posix()}" :')
        has_lines.append(f'  (init_file == "{key}") ||')
        print(f"  {rel}: {len(words)} x {width} -> {len(out)} x {narrow}")
    (BUILD / "inc" / "altsyncram_initmap.svh").write_text(
        "// Generated by synth/tools/prepare.py. Included inside altsyncram (uses its init_file parameter).\n"
        "localparam INIT_MEM =\n" + "\n".join(mem_lines) + '\n  "NONE";\n'
        "localparam integer HAS_INIT =\n" + "\n".join(has_lines) + "\n  0;\n")


def qip_files(qip, upstream):
    """Source files from a Quartus .qip, following nested QIP_FILEs; paths relative to upstream."""
    files = []
    for line in qip.read_text(encoding="latin-1").splitlines():
        m = re.match(r"\s*set_global_assignment\s+-name\s+(\w+)\s+(.*)", line)
        if not m:
            continue
        kind, arg = m.groups()
        j = re.search(r'\[file join \$::quartus\(qip_path\)\s+"?([^"\]\s]+)"?\s*\]', arg)
        path = (qip.parent / j[1]) if j else (upstream / arg.strip().strip('"'))
        if kind == "QIP_FILE":
            files += qip_files(path, upstream)
        elif kind in ("VHDL_FILE", "VERILOG_FILE", "SYSTEMVERILOG_FILE"):
            files.append((kind, path.resolve().relative_to(upstream.resolve()).as_posix()))
    return files


def write_sources(upstream, top=None, extra=(), replace=None):
    replace = dict(replace or {})
    files = [(k, p) for k, p in qip_files(upstream / "files.qip", upstream) if p not in SKIP]
    lines = ["# Generated by synth/tools/prepare.py from upstream/files.qip."]
    for kind, rel in files:
        path = (upstream / rel).as_posix()
        if top and rel == "rtl/X68K_top.vhd":
            path = top.as_posix()
        if rel in replace:
            path = replace.pop(rel).as_posix()
            # a replacement may be in another language (em3802.vhd -> next/rtl/x68k_midi.sv): read it by its suffix
            kind = {".vhd": "VHDL_FILE", ".sv": "SYSTEMVERILOG_FILE"}.get(Path(path).suffix, "VERILOG_FILE")
        if kind == "VHDL_FILE":
            lines.append(f"read_vhdl {{{path}}}")
        elif kind == "SYSTEMVERILOG_FILE" or rel.endswith(".sv"):
            lines.append(f"read_verilog -sv {{{path}}}")
        else:
            lines.append(f"read_verilog {{{path}}}")
    if replace:
        raise SystemExit(f"--replace: not in the source list: {', '.join(replace)}")
    for f in extra:
        cmd = "read_vhdl" if f.suffix == ".vhd" else "read_verilog -sv" if f.suffix == ".sv" else "read_verilog"
        lines.append(f"{cmd} {{{f.as_posix()}}}")
    (BUILD / "sources.tcl").write_text("\n".join(lines) + "\n")
    print(f"  {len(files)} source files")


def write_wrapper(upstream, top=None):
    """x68k_next_wrap: X68K_top's generics and ports, minus the tied inputs."""
    text = (top or upstream / "rtl/X68K_top.vhd").read_text(encoding="latin-1")
    ent = re.search(r"entity\s+X68K_top\s+is(.*?)end\s+X68K_top\s*;", text, re.S | re.I)[1]
    ent = re.sub(r"--[^\n]*", "", ent)
    gen_txt = re.search(r"generic\s*\((.*?)\)\s*;\s*port", ent, re.S | re.I)[1]
    port_txt = re.search(r"port\s*\((.*)\)\s*;", ent, re.S | re.I)[1]
    generics = [g.strip() for g in gen_txt.split(";") if g.strip()]
    ports = [p.strip() for p in port_txt.split(";") if p.strip()]
    names = lambda decls: [re.match(r"(\w+)", d)[1] for d in decls]
    kept = [p for p in ports if re.match(r"(\w+)", p)[1] not in TIES]
    pmap = [f"{n} => {n}" for n in names(kept)] + [f"{n} => {v}" for n, v in TIES.items()]
    gmap = [f"{n} => {n}" for n in names(generics)]
    vhdl = (
        "-- Generated by synth/tools/prepare.py: X68K_top with " + ", ".join(f"{k} => {v}" for k, v in TIES.items()) + ".\n"
        "library ieee;\nuse ieee.std_logic_1164.all;\n\nentity x68k_next_wrap is\ngeneric(\n\t"
        + ";\n\t".join(generics) + "\n);\nport(\n\t" + ";\n\t".join(kept) + "\n);\nend x68k_next_wrap;\n\n"
        "architecture rtl of x68k_next_wrap is\nbegin\n\tcore: entity work.X68K_top generic map(\n\t\t"
        + ",\n\t\t".join(gmap) + "\n\t) port map(\n\t\t" + ",\n\t\t".join(pmap) + "\n\t);\nend rtl;\n")
    (BUILD / "x68k_next_wrap.vhd").write_text(vhdl, encoding="latin-1")
    print(f"  wrapper: {len(kept)} ports, tied {', '.join(TIES)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--upstream", type=Path, default=SYNTH.parent / "upstream")
    ap.add_argument("--tie", action="append", default=[], metavar="PORT=VALUE",
                    help="tie another X68K_top port in the wrapper (VHDL value, or open for an output)")
    ap.add_argument("--top", type=Path, help="X68K_top.vhd to use instead of upstream's")
    ap.add_argument("--replace", action="append", default=[], metavar="REL=FILE",
                    help="read FILE instead of the upstream source REL")
    ap.add_argument("--add", type=Path, action="append", default=[], help="another source file to read")
    args = ap.parse_args()
    top = args.top.resolve() if args.top else None
    extra = [f.resolve() for f in args.add]
    for t in args.tie:
        port, value = t.split("=", 1)
        TIES[port] = value
    upstream = args.upstream.resolve()
    BUILD.mkdir(exist_ok=True)
    print("init files:")
    convert_init(upstream)
    for f in ("microrom.mem", "nanorom.mem"):
        shutil.copy(upstream / "rtl/FX68K" / f, BUILD / f)
    replace = {r.split("=", 1)[0]: Path(r.split("=", 1)[1]).resolve() for r in args.replace}
    write_sources(upstream, top, extra, replace)
    write_wrapper(upstream, top)


if __name__ == "__main__":
    main()
