"""Next build: vcreg's read mux without the entries its own doe never enables.

X68K_top uses vcreg's rdat only when doe = '1' (vr_rdat when vr_doe='1'), and doe is '1' only for R20, R21, the
control port (RCONT), the R0s/R1s/R2s video-controller registers, the system port DC and the rest of E8E00x. The
read-mux entries for CRTC R00-R19, R22 and R23 can never reach the bus, but synthesis can't see that across the
module boundary, so they cost a 16-bit, 22-way priority mux. Removing them doesn't change anything the CPU can read.

Usage: python -I next/tools/patch_vcreg_rdmux.py <upstream rtl/VIDEO/vcreg.vhd> <output .vhd>
"""
import re
import sys
from pathlib import Path

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
text = src.read_text(encoding="latin-1")
dead = [f"VC_R{n:02d}" for n in list(range(0, 20)) + [22, 23]]
n_removed = 0
for reg in dead:
    pat = rf"\n[^\n]*when addr\(23 downto 1\)={reg}\(23 downto 1\) else"
    m = [x for x in re.finditer(pat, text) if "rdat" not in x[0]]
    # only the read mux's lines start with a value expression; the write case uses 'when VC_Rnn(23 downto 1) =>'
    if len(m) != 1:
        raise SystemExit(f"{reg}: expected one read-mux line, found {len(m)}")
    text = text[:m[0].start()] + text[m[0].end():]
    n_removed += 1
dst.write_text(text, encoding="latin-1")
print(f"wrote {dst}: {n_removed} read-mux entries removed")
