"""Make an SD card image for the disk controller testbench (tb_disk.sv).

The file system is made by mkfs.fat (WSL) on a plain image file, so the layout (BPB, FATs, root) is the real tool's.
This script then adds, as Windows would leave them (a long-name entry before each short entry, a deleted entry):
  /MACHINES/X68000/FDD/GAME.XDF    1,261,568 bytes (a 2HD XDF), contiguous
  /MACHINES/X68000/FDD/FRAG.XDF    1,261,568 bytes, fragmented on purpose (5 pieces: the controller follows them)
  /MACHINES/X68000/HDD/DISK.HDS    4 MB, contiguous
  /MACHINES/X68000/HDD/DISK.HDF    2 MB (a SASI disk), fragmented on purpose (3 pieces)
  /MACHINES/X68000/FDD/README.TXT  300 bytes: not a disk image (the Next's file selector offers it all the same)
  /MACHINES/X68000/SRAM.DAT        16 KB, the battery SRAM's image
  /MACHINES/X68000/FDD/GAME.DIM    1,261,824 bytes (a 2HD DIM: 256-byte header + 2,464 sectors)
  /MACHINES/X68000/CORE.CFG        with "HDMI=DVI", "Midi=On" and "Turbo=On" lines (the options)
File contents: byte k of sector s of file f is pattern(f, s, k) (tb_disk.sv computes the same).
Output (next/build/sim_disk/): card_<fat>.img and card_<fat>.hex, the non-zero sectors for the testbench
("<sector hex> <512 bytes hex>" per line).

Usage: python -I next/sim/disk/make_card_image.py fat32|fat16
"""
import struct
import subprocess
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parents[2] / "build" / "sim_disk"
FILES = {"GAME.XDF": (1, 1261568), "FRAG.XDF": (2, 1261568), "DISK.HDS": (3, 4 * 1024 * 1024), "SRAM.DAT": (4, 16384),
         "GAME.DIM": (5, 1261824), "DISK.HDF": (6, 2 * 1024 * 1024), "README.TXT": (7, 300)}
PIECES = {"FRAG.XDF": 5, "DISK.HDF": 3}                 # the fragmented images, in so many pieces


def pattern(fid, s, k):
    return ((fid << 5) ^ (s * 7) ^ k ^ (s >> 8)) & 0xFF


def wsl_path(p):
    p = str(p.resolve()).replace("\\", "/")
    return "/mnt/" + p[0].lower() + p[2:]


class Fat:
    def __init__(self, img):
        self.img = img
        b = img[0:512]
        self.spc = b[13]
        rsvd, self.nfats, rootents = struct.unpack_from("<HBH", b, 14)
        fatsz = struct.unpack_from("<H", b, 22)[0]
        self.fat32 = fatsz == 0
        if self.fat32:
            fatsz = struct.unpack_from("<I", b, 36)[0]
            self.root_clus = struct.unpack_from("<I", b, 44)[0]
        self.fat_start, self.fatsz = rsvd, fatsz
        self.root_start = rsvd + self.nfats * fatsz
        self.root_secs = (rootents * 32 + 511) // 512
        self.data_start = self.root_start + self.root_secs
        total = struct.unpack_from("<H", b, 19)[0] or struct.unpack_from("<I", b, 32)[0]
        self.nclus = (total - self.data_start) // self.spc + 2
        self.next_free = 3 if self.fat32 else 2

    def set_fat(self, c, v):
        for f in range(self.nfats):
            off = (self.fat_start + f * self.fatsz) * 512
            if self.fat32:
                struct.pack_into("<I", self.img, off + c * 4, v & 0x0FFFFFFF)
            else:
                struct.pack_into("<H", self.img, off + c * 2, v & 0xFFFF)

    def eoc(self):
        return 0x0FFFFFFF if self.fat32 else 0xFFFF

    def alloc(self, n, gap_every=0):
        """n clusters: contiguous, or (gap_every) with a free cluster skipped after every gap_every clusters."""
        cl = []
        while len(cl) < n:
            if gap_every and cl and len(cl) % gap_every == 0:
                self.next_free += 1
            cl.append(self.next_free)
            self.next_free += 1
        for a, b in zip(cl, cl[1:] + [None]):
            self.set_fat(a, b if b else self.eoc())
        return cl

    def sector(self, c):
        return self.data_start + (c - 2) * self.spc

    def dir_sectors(self, dclus):
        if dclus == 0:
            return list(range(self.root_start, self.root_start + self.root_secs))
        secs, c = [], dclus
        while True:
            secs += list(range(self.sector(c), self.sector(c) + self.spc))
            off = (self.fat_start * 512) + (c * 4 if self.fat32 else c * 2)
            n = struct.unpack_from("<I" if self.fat32 else "<H", self.img, off)[0]
            if n >= (0x0FFFFFF8 if self.fat32 else 0xFFF8):
                return secs
            c = n

    def add_entry(self, dclus, raw32):
        for s in self.dir_sectors(dclus):
            for e in range(0, 512, 32):
                o = s * 512 + e
                if self.img[o] in (0, 0xE5):
                    self.img[o:o + 32] = raw32
                    return
        raise SystemExit("directory full")

    def add(self, dclus, name83, attr, clus, size, longname):
        n11 = name83.split(".")[0].ljust(8) + (name83.split(".")[1] if "." in name83 else "").ljust(3)
        n11 = n11.encode()
        csum = 0
        for ch in n11:
            csum = (((csum & 1) << 7) + (csum >> 1) + ch) & 0xFF
        lfn = bytearray(32)                               # one long-name entry (up to 13 characters)
        name16 = (longname + "\0").encode("utf-16-le").ljust(26, b"\xff")
        lfn[0] = 0x41; lfn[11] = 0x0F; lfn[13] = csum
        lfn[1:11] = name16[0:10]; lfn[14:26] = name16[10:22]; lfn[28:32] = name16[22:26]
        self.add_entry(dclus, bytes(lfn))
        e = bytearray(32)
        e[0:11] = n11; e[11] = attr
        struct.pack_into("<HHI", e, 20, clus >> 16, 0, 0)
        struct.pack_into("<HI", e, 26, clus & 0xFFFF, size)
        self.add_entry(dclus, bytes(e))

    def mkdir(self, parent, name):
        c = self.alloc(1)[0]
        base = self.sector(c) * 512
        self.img[base:base + self.spc * 512] = bytes(self.spc * 512)
        dot = bytearray(32); dot[0:11] = b".          "; dot[11] = 0x10
        struct.pack_into("<HHI", dot, 20, c >> 16, 0, 0); struct.pack_into("<HI", dot, 26, c & 0xFFFF, 0)
        dd = bytearray(32); dd[0:11] = b"..         "; dd[11] = 0x10
        pc = 0 if (parent == getattr(self, "root_clus", 0)) else parent
        struct.pack_into("<HHI", dd, 20, pc >> 16, 0, 0); struct.pack_into("<HI", dd, 26, pc & 0xFFFF, 0)
        self.img[base:base + 32] = dot; self.img[base + 32:base + 64] = dd
        self.add(parent, name, 0x10, c, 0, name.capitalize())
        return c


def main():
    kind = sys.argv[1] if len(sys.argv) > 1 else "fat32"
    OUT.mkdir(parents=True, exist_ok=True)
    img_path = OUT / f"card_{kind}.img"
    mb = 64 if kind == "fat32" else 16
    img_path.write_bytes(bytes(mb * 1024 * 1024))
    args = ["-F", "32", "-s", "8"] if kind == "fat32" else ["-F", "16", "-s", "4"]
    subprocess.run(["wsl", "/usr/sbin/mkfs.fat", *args, "-n", "X68K", wsl_path(img_path)], check=True,
                   capture_output=True)
    img = bytearray(img_path.read_bytes())
    fat = Fat(img)
    root = fat.root_clus if fat.fat32 else 0
    # a deleted entry first, as an editor leaves behind
    gone = bytearray(32); gone[0:11] = b"\xe5LDFILE TXT"; gone[11] = 0x20
    fat.add_entry(root, bytes(gone))
    m = fat.mkdir(root, "MACHINES")
    x = fat.mkdir(m, "X68000")
    fdd = fat.mkdir(x, "FDD")
    hdd = fat.mkdir(x, "HDD")
    for name, (fid, size) in FILES.items():
        n = (size + fat.spc * 512 - 1) // (fat.spc * 512)
        p = PIECES.get(name, 0)
        cl = fat.alloc(n, gap_every=(n + p - 1) // p if p else 0)
        nsec = (size + 511) // 512                      # GAME.DIM ends half way into its last sector
        for s in range(nsec):
            c = cl[s // fat.spc]
            lba = fat.sector(c) + s % fat.spc
            img[lba * 512:(lba + 1) * 512] = bytes(pattern(fid, s, k) for k in range(512))
        folder = hdd if name.endswith(("HDS", "HDF")) else x if name == "SRAM.DAT" else fdd
        fat.add(folder, name, 0x20, cl[0], size, name.lower())
        print(f"  {name}: {size} bytes from cluster {cl[0]}{f' ({p} pieces)' if p else ''}")
    # core.cfg, as make_card.py writes it plus the HDMI override (CRLF, as a Windows editor leaves it)
    cfg = b"".join(ln + bytes([13, 10]) for ln in (b"name=Sharp X68000", b"; a comment",
                                                    b"resource=IPLROM.BIN,240", b"HDMI=DVI", b"Midi=On", b"Turbo=On",
                                                    b"config=248,0"))
    cl = fat.alloc(1)
    lba = fat.sector(cl[0])
    img[lba * 512:lba * 512 + len(cfg)] = cfg
    fat.add(x, "CORE.CFG", 0x20, cl[0], len(cfg), "core.cfg")
    img_path.write_bytes(img)
    with open(OUT / f"card_{kind}.hex", "w") as f:
        for s in range(len(img) // 512):
            sec = img[s * 512:(s + 1) * 512]
            if any(sec):
                f.write(f"{s:08x} {sec.hex()}\n")
    print(f"{img_path}: {kind}, {fat.spc} sectors per cluster, data from sector {fat.data_start}")


if __name__ == "__main__":
    main()
