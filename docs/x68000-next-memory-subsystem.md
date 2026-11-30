# X68000 on the ZX Spectrum Next KS3: SRAM memory subsystem

Design for replacing the MiSTer core's SDRAM + DDR3 + block-RAM memory system with one built on the KS3's 4 MB
asynchronous SRAM. Status: **design, not yet implemented or simulated.** Figures marked *estimate* are to be replaced
by synthesis and simulation results; items in section 13 still need checking.

Source references are to the MiSTer core in `upstream/` (MiSTer-devel/X68000_MiSTer, commit 4ed1454) and to the KS3
firmware source (`src/firmware` in the KS3 distribution).

---

## 1. What this replaces, and what it keeps

The new subsystem replaces three blocks. Their cost, from the Vivado synthesis of `X68K_top`
(`synth/reports/trim_a100t/`):

| Block | Job today | LUTs | Block RAM (36 Kb tiles) |
|---|---|---|---|
| `memcont` (`SDRAMC` 2,820 + `cachecont` 4,649) | SDRAM controller, CPU read cache and write-back buffers, video line caches, floppy caches | 7,444 | 20 (40 RAMB18) |
| `gvram_ctrl` + `gvram_bram` | lower 256 KB of GVRAM in block RAM | 527 | 68 (64 RAMB36 + 8 RAMB18) |
| `tvram_ddr` | TVRAM in DDR3, through the MiSTer ARM side | 264 | 0 |
| **Total** | | **8,235** | **88** |

The XC7A35T has 50 tiles in total, so the 88 tiles alone rule out the current design.

It **keeps** these blocks and their interfaces unchanged, so the first version of the port can reuse the video and
CPU logic as is:

- `X68mmapCV`: 68000 address decode. It still produces the core's internal `ram_addr / ram_rd / ram_wr / ram_rmw /
  ram_rmwmask / ram_ack` bus, with GVRAM in the core's *canonical* layout (one 16-bit word per pixel, nibble *n* =
  page *n*).
- `vidcont`: it still issues next-line requests on the 8 GVRAM ports (`g00`–`g03`, `g10`–`g13`: two ping-pong
  banks, `ramsel`, × four pages) and the 2 TVRAM ports (`t0`, `t1`), and reads the words back by address during the
  line.
- `rastercopy` and the GVRAM fast-clear sequencer (`gvclr_*` in `X68K_top`).

The only changes outside the new subsystem: `X68K_top` loses its SDRAM, DDR3 and BRAM-split routing (about 60 lines
around `X68K_top.vhd:3139-3420`), and `X68mmapCV`'s ROM loader path (`ldr_*`) goes unused (section 10).

## 2. The hardware

| | |
|---|---|
| FPGA | Artix-7 XC7A35T-2CSG324: 20,800 LUT6, 41,600 FF, 50 × 36 Kb block RAM |
| SRAM | ISSI IS61WV204816BLL-10TLI (or equivalent): 2M × 16, 10 ns, one chip select, OE, WE, UB/LB byte enables, 21 address lines |
| SRAM timing (‑10 grade) | tRC = tAA = 10 ns; tWC = 10 ns; WE pulse ≥ 8 ns (*check tSD, tHZOE, tDOE in the datasheet*) |
| Firmware | The KS3 firmware can load files into SRAM before starting the core (section 10) |

## 3. Clock and SRAM interface

**Memory clock 80 MHz** (12.5 ns), from the same MMCM as the 40 MHz system clock. This is the core's existing
`RCFREQ = 80` and `ramclk`/`sysclk` relationship (`X68000.sv:154-155`), so `ram_ce` and the existing CPU-side
timing assumptions stay valid.

**Every access is one 2-clock slot (25 ns): reads and writes alike.** That gives **40 M accesses/s = 80 MB/s**,
with no turnaround clocks between reads and writes. Every SRAM output is registered in the IOB. The control edges
that need to sit mid-slot use ODDR, so the slot has fixed, symmetric margins:

```
clock          |  C0 (0 ns)        |  C1 (12.5 ns)     |  C0' (25 ns)
address, CE    |==== slot N ==================================|==== slot N+1
read:  OE_n    |  ¯¯¯¯¯¯\________________________________/¯¯¯  (low from +6.25 ns, ODDR)
       data in |                       [ valid ~17 ns ]  ^ sampled in IOB at 25 ns
write: WE_n    |  ¯¯¯¯¯¯\__________________/¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯  (low +6.25 .. +18.75 ns, ODDR)
       data oe |  ______/¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯¯\___  (driven from +6.25 ns)
```

- **Read:** the address leaves the IOB at 0 + tCO (≈ 4-6 ns), data is valid at the pins after tAA (10 ns) plus board
  delay, so by about 17-18 ns, and it is sampled at 25 ns. That leaves ≈ 5 ns of margin with no phase-shifted clock.
  Back-to-back reads are safe: the SRAM's output hold (tOHA) plus the next address's tCO keeps slot N's data valid
  past its sample edge.
- **Write:** the address is stable 6.25 ns before WE falls (tSA = 0) and 6.25 ns after it rises (tHA = 0). WE is low
  for 12.5 ns (≥ 8 ns), and the data is valid for about 12 ns before WE rises (≥ tSD).
- **Turnaround:** OE is asserted, and the FPGA's data output enabled, only from +6.25 ns. When a write follows a read,
  the SRAM releases the bus (tHZOE, a few ns after OE rises) before the FPGA drives it. When a read follows a write,
  the FPGA releases the bus at the slot boundary, 6.25 ns before OE asks the SRAM to drive.

*Fallback:* if board tests show too little margin, use 3-clock writes (as in NX32's `sn_sram_ctrl.sv`). Writes
then run at 26.7 M/s, and the budget in section 6 still closes because display traffic is all reads.

**Measured on a KS3** (`sramtest/`, 2026-11-27): this interface, with 2-clock reads *and* writes at 80 MHz and slow
slew, ran 447 passes (about 15 × 10⁹ accesses, including back-to-back read/write turnarounds) with no errors. The
read-capture sweep found data valid from **≤ 12.50 ns** (the sweep's earliest point) to **36.74 ns** after the
address is launched. That leaves ≥ 12.5 ns of margin before and 11.7 ns after the 25 ns sample point. The invalid
band between one read's data and the next is under 1 ns: this SRAM holds the old data until the new data appears.
A warm soak then ran 2,622 passes (about 85 × 10⁹ accesses) with no errors, and 3-clock writes also ran clean. The
window's late edge varies between sweeps, from 35.36 to 36.78 ns, probably with the data pattern (each sweep uses new
random data), so the worst late margin seen is **10.4 ns**.
**1-clock reads at 80 MHz, measured** (`sramtest` built with RD = 1; reads back to back at one per clock, writes
2 clocks, and a write held off one clock after a read): 591 passes with no errors. Data is valid from **12.23 ns** to
**22.29 ns** after the address (a window of about 10 ns). At the 18.30 ns capture point that leaves 6.1 ns early and
4.0 ns late; the window's centre is 17.3 ns. That is a third of the 2-clock margin, and it depends on the SRAM's real
speed ("or equivalent" parts may differ). **Decision: 2-clock reads stay the baseline** (no calibration, 10+ ns
margins, and section 6's budget fits). 1-clock reads are a ready option if bandwidth runs short (e.g. raster-copy speed):
add a start-up calibration that sweeps the capture phase as `sramtest` does (≈ 200 LUTs) and centres it in the window.

The PHY is a direct adaptation of NX32's `sn_sram_ctrl.sv` (about 50 LUTs): one more address line (21, already
there), ODDR on OE, WE and the data output enable, and 2-clock writes.

## 4. SRAM memory map

Pages are the firmware's 16 KB SRAM pages (section 10). Physical SRAM byte addresses:

| SRAM address | Pages | Contents | X68000 address | Loaded by |
|---|---|---|---|---|
| `000000`–`1FFFFF` | 0–127 | Main RAM, **2 MB** | `000000`–`1FFFFF` | — (the IPL clears it) |
| `200000`–`27FFFF` | 128–159 | GVRAM, 4 banks × 128 KB, bank-packed (section 5) | `C00000`–`DFFFFF` (mode-dependent) | — |
| `280000`–`2FFFFF` | 160–191 | TVRAM, 4 planes × 128 KB, interleaved word by word as the core addresses it (word *w* of plane *p* at word 4*w* + *p*), so a display group of 4 planes is 4 consecutive words | `E00000`–`E7FFFF` | — |
| `300000`–`3BFFFF` | 192–239 | CG ROM, 768 KB | `F00000`–`FBFFFF` | firmware `resource=` |
| `3C0000`–`3DFFFF` | 240–247 | IPL ROM, 128 KB | `FE0000`–`FFFFFF` | firmware `resource=` |
| `3E0000`–`3FFFFF` | 248–255 | Spare 128 KB: firmware config block (page 248), selected filenames (page 249), free | — | firmware `config=`, `userfile=` |

- **2 MB of main RAM** is what the EXPERT, XVI and Compact shipped with, and is enough for nearly all software.
  4 MB leaves no room for more: 2 MB + 1 MB video + 896 KB ROM + the 128 KB spare = 4 MB.
- **Floppy and hard-disk images are not in SRAM.** The XDF floppy path and the SASI/SxSI drives already move data
  sector by sector through block RAM buffers (`fdcbuf`, `sasibuf*`), so they need only SD-card access (section 10).
  The MiSTer core's whole-image floppy buffer in SDRAM (`fde_*`, `fec_*` in `memcont`) belongs to the D88 path, which
  the Next build drops.
- Firmware pages 16, 18 and 21 lie inside main RAM, which is not preloaded, so they don't matter (section 10).
- The X68000's 16 KB battery-backed SRAM stays in block RAM (`nvmemu`/`nvmeml`), as it is now.

## 5. GVRAM organisation: bank-packed, like the real machine

This choice sets the display bandwidth, and it is the one real departure from the MiSTer core's internal layout.

**The problem with the canonical layout.** The core stores GVRAM as one 16-bit word per pixel, with page *n* in
nibble *n*. In the 16-colour 4-page mode, each page has its own scroll registers, so `vidcont` fetches each page's
line from a different place: **4 × 512 words = 2,048 accesses per line**. A 31 kHz line has 1,270 slots (section 6),
so that layout cannot work on one SRAM. The MiSTer core gets away with it by spreading GVRAM over block RAM and SDRAM.

**The fix: store each page's nibbles packed together.** This is how the real X68000 builds GVRAM: four independent
4-bit-wide memories, one per page. Bank *b* holds page *b*'s 512 × 512 nibbles, 4 pixels per 16-bit word:

```
canonical word index  w = y*512 + x      (0 .. 256K-1; nibble b = page/bank b)
bank-packed address   = GV_BASE + b*0x10000 words + (w >> 2),   nibble (w & 3)
```

One 16-bit access now carries 4 pixels of one page, so **a whole line of all four independently scrolled pages is
4 × 128 = 512 accesses** (+1 per bank when the scroll isn't a multiple of 4 pixels). That holds in every mode:

| Mode | What `vidcont` reads | Bank reads per line (512 or 768 visible) |
|---|---|---|
| 16 colours, 4 pages, independent scroll | each page port: its own bank | 4 × 129 = 516 |
| 256 colours, 2 pages | each page port its own bank, as in 16 colours: `vidcont` builds page 0's pixel from port 0's nibble 0 and port 1's nibble 1 (`g80_ddat`), page 1's from ports 2 and 3 | 4 × 129 = 516 |
| 65,536 colours, 1 page | ports g0–g3 each take a quarter line; every pixel needs banks 0-3 at the same index | 4 × 128 = 512 |
| 1024 × 1024, 16 colours | one page; each 512 × 512 quadrant is one bank | ≤ 2 × 129 = 258 (768 visible) |

**CPU access** goes through a translator: canonical word address + nibble mask → per-bank operations. The SRAM has
only byte enables, so a nibble write is a read-modify-write (2 slots):

| CPU access | Slots |
|---|---|
| 16-colour read / write | 1 / 2 (one bank) |
| 256-colour read / write | 2 / 4 (two banks) |
| 65,536-colour read / write | 4 / 8 (four banks) |

At 10 MHz a 68000 bus cycle is 400 ns = 16 slots, so even a 65,536-colour write (8 slots = 200 ns) completes within
the cycle. In 20 MHz turbo it can add about one wait state to 65,536-colour GVRAM writes. *Optional later:* a
4-entry write-combining buffer turns 4 consecutive 65,536-colour pixel writes into 4 whole-word writes with no
read-modify-write.

## 6. Clients and bandwidth budget

The worst case is the shortest line: **31.5 kHz → 31.75 µs = 2,540 clocks = 1,270 slots.** The 24 kHz and 15 kHz
modes have longer lines and no more data per line.

| Client | Pattern | Slots per line, worst case |
|---|---|---|
| GVRAM display | next line, 4 banks, ≤ 129 words each (section 5) | 516 |
| TVRAM display | next line, 4 planes × 64 words (the 1024-pixel line `vidcont` asks for) | 256 |
| **Display total** | | **772 (61%)** |
| CPU and DMA (68000 bus) | ≤ 1 access per 400 ns at 10 MHz = 79 per line; each 1-8 slots | typical 80-160, pathological ~630 |
| GVRAM fast clear | whole-word writes (each packed word belongs to one bank, so no read-modify-write) for the banks being cleared; replaces their display reads | net 0 |
| Raster copy | one raster = 4 lines × up to 4 planes × 64 words: 1,024 reads + 1,024 writes | 2,048 per raster |

**Normal display + CPU fits:** 772 + 160 = 932 of 1,270 slots (73%).

**Raster copy is the one thing that doesn't fit the real machine's timing.** On the X68000 a raster copy is free:
TVRAM is multiport VRAM, which copies a whole row internally in one transfer cycle. Here one 4-plane raster copy takes
2,048 slots: about 1.6 line times on its own (in vertical blank), or several lines during display. The existing
`rcpybusy` handshake (`X68mmapCV`'s `rcpybusy`) already holds off the CPU until a copy finishes, so software sees a
slower copy, not a wrong one. Text scrolling that copies a raster every horizontal blank, on all 4 planes, will run
about 1.6× slower in the worst case. *To measure on real software;* copying only the planes in `cplane` (already
supported) reduces it.

## 7. Arbiter

One request is granted per slot, at the slot boundary (80 MHz domain). Priority order:

1. **Display fetch, when urgent.** The fetch engine knows its remaining words *W* for the next line and the slots *S*
   left before the line swap (`ramsel` toggle). It is urgent when *S* − *W* < 64.
2. **CPU/DMA bus access.** A read-modify-write is one locked pair (read slot, then write slot). A multi-bank or
   multi-plane operation is a short locked sequence (≤ 8 slots).
3. **Display fetch** (normal), in bursts of up to 8 words, after which the CPU gets a look-in.
4. **GVRAM fast clear.**
5. **Raster copy.**

The CPU's latency is then normally ≤ 3 slots (75 ns) on top of its own access. Display can only be late if the CPU
consumes more than about 400 slots in one line, which the urgency rule prevents at the cost of CPU waits in that
line. *Instrument:* a counter for urgent-mode slots and the worst CPU wait, readable over a debug register, to check
these bounds on real software.

## 8. Display fetch engine and line buffers

**Requests.** `vidcont` sets the next-line addresses on the inactive bank's ports (`ramsel`) during the current line
(`vidcont.vhd:1323-1390`). At each line boundary, the engine captures the next-line request set:
- per page port: the line, the scroll position, the colour mode `gmode` and the 1024-mode flag `memres`
- per TVRAM port: the 64-word block address

It then works out which banks and words to read (table in section 5) and fills the buffers before the next boundary.
`vidcont` doesn't use the acks today (`gXX_ack` is left open in `X68K_top`), so the only requirement is the deadline.

**GVRAM bank buffers:** one per bank, each 2 (ping-pong) × 256 packed words × 16 bits, written at 80 MHz and read at
`vidclk`. That's **4 RAMB18 (2 tiles)** in total, against the 68 tiles of the current `gvram_bram`.

**Read-side adapter.** It presents `g00`–`g13_rdat` exactly as `vidcont` expects them: the canonical word for the
address on the port. Each bank buffer is read once per pixel, at an address chosen by mode. The adapter then places
nibble (*w* & 3) of each bank's packed word into canonical nibble *b*:
- 16 colours: each port reads its own bank.
- 256 colours: port 0 reads banks 0+1, port 2 reads banks 2+3.
- 65,536 colours: the active quarter-line port reads banks 0-3 at one index.
- 1024 mode: the quadrant's bank, placed at the nibble `vidcont` selects with `datsel`.

**TVRAM buffers:** 4 planes × 2 × 64 words, as today's `T0xRcache`/`T1xRcache`. Use distributed RAM, about 170 LUTs,
or one RAMB36 in 64-bit-wide mode if block RAM turns out to be the looser resource. Decide after synthesis.

## 9. Raster copy and fast clear

- **Raster copy:** `rastercopy` is unchanged. It issues 8 block requests per raster (`sel` 0-7). Each is 32 words ×
  the planes in `cplane`, read into a 32 × 64-bit LUT-RAM staging buffer (as `tvram_ddr.sv` does) and written back.
  Any TVRAM line-buffer contents for a destination line are invalidated, as in `tvram_ddr.sv:243-244`.
- **Fast clear:** the existing sequencer supplies per-page clear addresses (`g0`–`g3_caddr`/`_clear`). The engine
  writes zero words to those banks' line ranges in place of reading them, so the display shows the cleared (zero)
  pixels on that line, as the real machine does.

## 10. Boot, ROMs and disk images: the KS3 firmware loader

The KS3 firmware (`src/firmware/app/src/cores.c`) reads the core's `core.cfg` before starting it. This takes over
what MiSTer's ARM side does with `ioctl`:

```
name=Sharp X68000
resource=CGROM.DAT,192        ; 768 KB  -> SRAM 300000
resource=IPLROM.DAT,240       ; 128 KB  -> SRAM 3C0000
userfile=hdd,SCSI hard disk,249,2,0      ; flag 2: write the 8.3 filename, don't load the file
userfile=fdd,Floppy A,249,2,16
userfile=fdd,Floppy B,249,2,32
config=248,0                  ; video/PS2/etc. settings, which userfiles were chosen, core path
```

What the firmware does, from its source:

- **Pages are 16 KB, 0-255** (`unsigned char pageId`), so the whole 4 MB is reachable. The 0-31 limit in
  `docs/extracores/extracoresinstructions.txt` is out of date. **Confirmed on a KS3** (`sramtest/`): files for pages
  22, 127, 128 and 255 each landed exactly on their page, with no wrap at 2 MB.
- **Byte order is little-endian** (measured): byte 2n of a file goes into the low byte (D7-D0, LB) of SRAM word n,
  byte 2n+1 into the high byte. The 68000 is big-endian: its even byte is D15-D8 (UDS). So the ROMs, loaded as
  dumped, arrive byte-swapped. The memory controller keeps D15-D8 = the even byte for RAM, and swaps the bytes of
  the X68000's reads from the CG and IPL areas back.
- **Pages 16, 18 and 21 are refused.** `loadResource` stops loading, silently truncating the file, when it reaches
  one of them. All preloaded files above sit at page 192 and up.
- **Order:** resources and user files are processed in file order; the config block is written last.
- **Filename mode (flag bit 1)** writes the selected file's name (≤ 16 bytes) at the given page and offset. The
  firmware is built without long filenames (`ffconf.h`: `_USE_LFN 0`), so it is a plain **8.3 name**. The core can
  match it directly against FAT directory entries, with no long-filename parsing. The config block gives the core
  folder (`/MACHINES/<dir>/`), and the subfolder is fixed by `core.cfg`.
- **Listing limit:** the picker shows at most 80 files per folder (`MAX_FILE_ITEMS`).

**ROM files:** MiSTer's `boot.rom` is one 1 MB image of `F00000`-`FFFFFF`. A small tool splits it into `CGROM.DAT`
(the first 768 KB) and `IPLROM.DAT` (the last 128 KB), dropping the unused SCSI-ROM area in between, and swaps each
byte pair (see byte order above). *Check the `boot.rom` layout before writing the tool.*

**Disk images** (outline only; this needs its own design):
- The core needs SD sector access, plus enough FAT32 to turn an 8.3 name in a known folder into a start sector.
- Requiring each image to be stored contiguously (one fragment) makes this "find the directory entry, check the
  cluster chain once, then add an offset". That's small enough for a hardware state machine or a tiny soft CPU
  (e.g. bit-serial SERV, a few hundred LUTs), instead of a full VexRiscv.
- The firmware menu covers choosing images at start-up. Swapping floppies during a game, which most multi-disk
  X68000 games need, requires an in-core menu.

## 11. As built, and measured

**Built:** `next/rtl/x68k_sram_mem.sv` (with `x68k_sram_phy.sv`), integrated by `next/tools/make_top.py`, which makes
the Next variant of `X68K_top` (memcont, tvram_ddr, gvram_ctrl and the SDRAM/DDR3 ports out; the SRAM pins in).
It differs from sections 7-9 in a few ways, all simpler:

- **Line caches per port, like memcont's**, instead of per-bank ping-pong buffers with a read-side adapter: each of the
  8 GVRAM ports has a 512-word cache of canonical words (one RAMB18, written 32 bits at a time), filled when the
  port's line changes. Ports asking for the same line share one fetch of the union of their banks, so the four
  quarter-line ports of 65,536-colour mode cost one line (512 reads), and 16 colours with 4 scrolled pages costs
  4 × 128. `vidcont` is unchanged and needs no adapter.
- **Arbitration by turns, not urgency:** work goes in chunks (a CPU access; a fill, clear or copy group of 1-8
  accesses), and the CPU and the rest alternate when both wait. A 68000 bus access is at most one per 16 slots, so
  the display keeps most slots in practice; the urgency rule and its counters are left for when real software shows a
  need.
- **Cache invalidation** as the MiSTer core does it: CPU writes into a cached GVRAM line (as `gvram_ctrl`) or TVRAM
  block (as `tvram_ddr`), raster-copy destinations and fast clears invalidate it.
- **TVRAM caches:** one 64 × 64 block RAM per port, written a plane at a time through byte enables (2 RAMB36).
- **The SCSI ROM area** (`FC0000`-`FDFFFF`) is not stored and reads `FFFF`.

**Verified** (`next/sim/tb_sram_mem.sv`, xsim, against `sramtest/sim/sram_model.sv` with the full 2M words and a
reference model of canonical memory): CPU reads, byte writes and masked read-modify-writes in every region, GVRAM
fills in all four modes on both port sets read back through `vclk`, TVRAM fills, invalidation on CPU writes, fast
clear with merged pages, raster copy, 20,000 random CPU operations with the display ports changing lines throughout,
and the whole SRAM image compared through the bank-packing map at the end: **34,480 checks, 0 errors, on the RTL and
on the post-synthesis netlist** (`run_sim.ps1 -Netlist`).

**Measured** (Vivado 2025.2, out of context on xc7a100t, same ties as the trimmed run: IKAOPM, XDF floppy, no MIDI):

| | LUTs | Block RAM tiles |
|---|---|---|
| Trimmed core, MiSTer memory system | 31,314 | 132.5 |
| Trimmed core, SRAM memory system | **22,180** | **49.5** |
| of which `x68k_sram_mem` | 847 | 6 (8 RAMB18 + 2 RAMB36) |
| Standalone `x68k_sram_mem` on XC7A35T: 923 LUTs, 1,185 FFs, 80 MHz met with 3.1 ns slack (synthesis estimate) | | |

The saving (−9,134 LUTs) is more than the −6.5k estimated: the old memory system was 8,235 LUTs, and with block
RAM freed Vivado also moved the scanline buffer `VLBUF1` and the palettes from LUT RAM into block RAM (≈ 1k LUTs).
Block RAM is now 49.5 of the XC7A35T's 50 tiles: the rest is mostly the X68000's own memories (sprite PCG 32 KB and
BG 16 KB: 12 RAMB36; battery SRAM 16 KB: 4 RAMB36; scanline buffers, disk buffers). Dropping D88 frees about 3 tiles
(`tracktable`, `fecbuf`, D88 sector buffers); the battery SRAM could move into SRAM's spare 128 KB (−4 tiles) if
needed.

**Next steps measured on top** (same flow; `synth/reports/next_mem_dma_nod88_a100t`):

| | LUTs | Tiles |
|---|---|---|
| SRAM memory system (above) | 22,180 | 49.5 |
| + one-adder DMA channel (`synth/experiments/dma/patch_dma1ch.py`): DMA 6,619 → 4,811 | | |
| + D88 floppy path off (`next/tools/patch_diskemu_nod88.py`): `diskemu` 2,496 → 1,064 (SASI/SxSI and battery-SRAM load/save stay), and the D88-only FDC `FDCs` (1,781) is removed with it | | |
| **All three** | **17,100** | **46.5** |
| + `vcreg` read mux without the entries its `doe` never enables (`next/tools/patch_vcreg_rdmux.py`) | 17,025 | 46.5 |
| + fx68k nanocode ROM in block RAM (`next/tools/patch_fx68k_nanorom.py`) | **16,650** | **47.5** |

The D88 patch only makes `diskemu`'s floppy image load/save states unreachable. With `disk_mode` = '1' they could not
be entered anyway (`X68K_top` masks the floppy bits of `mist_mounted` and `mist_ack` for D88), so behaviour is
unchanged. **The DMA patch is checked in simulation** (`next/sim/dma/run_dma_equiv.ps1`): the original and patched
channel side by side, 3,000 random channel set-ups programmed as software would (all transfer sizes, port sizes,
device types, count/increment modes, request modes, chaining), run against a random bus, DRQ, PCL, DONE and IACK,
with register accesses during transfers. 6.6 million clocks, every output compared every clock: **0 mismatches**.
Every reachable address step fired (MAR +-1/2/4, DAR +-1/2/4/8, MTC -1/-2). MAR -3 and DAR -6 / -3 never fire, in
the original either: DAR -3 is never set, and long transfers to an 8-bit port, the only case reaching -3/-6, always
take the channel's `ST_L32_*` path instead.

With the Next platform (+2,000) and the SD/FAT helper (+600) this projects to **≈ 19.25k of 20,800 LUTs**: it
fits, but about 550 above the ≈ 18.7k that routes comfortably. `vidcont` (≈ 790) was reviewed and left alone: it is
scroll, sprite and colour-mixing arithmetic with no large redundancy (its second set of `_pending` scroll adders is a
deliberate 15 kHz / double-scan raster-scroll fix; merging it would save ≈ 70 LUTs at the cost of changing the
memory-port addresses for a clock at each line boundary). The remaining big lever is J68 for fx68k (2,896 → ≈ 1,250,
at the cost of cycle accuracy and bus error).

### Original estimate

New subsystem, *estimate* (to replace with synthesis):

| Part | LUTs |
|---|---|
| SRAM PHY (adapted `sn_sram_ctrl.sv`) | 60 |
| Arbiter, urgency, locked sequences | 150 |
| Display fetch engine (request capture, bank/plane address generation, bursts) | 450 |
| Line-buffer read adapters | 250 |
| CPU path (bank translation, read-modify-write, multi-plane/mask TVRAM writes) | 400 |
| Raster copy engine and staging buffer | 120 |
| Fast clear | 80 |
| TVRAM buffers (distributed RAM) | 170 |
| **Total** | **≈ 1,700 LUTs, 2 block RAM tiles** |

**Saving:** ≈ 8,235 → 1,700 LUTs (**−6.5k**), and 88 → 2 tiles (**−86**).

**Whole-core projection** (XC7A35T: 20,800 LUTs, 50 tiles):

| Step | LUTs | Tiles |
|---|---|---|
| Trimmed core today (IKAOPM, XDF floppy, no MIDI): measured | 31,314 | 132.5 |
| DMA one-adder change: measured standalone | −2,037 | |
| This memory subsystem: **measured −9,134** (see above; the projection keeps the estimate) | −6,535 | −86 |
| Next platform (HDMI/VGA out, PS/2, SD, DACs, from NX32's numbers) | +2,000 | |
| Disk-image lookup (SD + FAT helper): *estimate* | +600 | |
| D88 floppy removed, SASI/SxSI split out of `diskemu`: *estimate* | −3,400 | −5.5 |
| **Projected** | **≈ 21,900** | **≈ 41** |

Block RAM now fits. LUTs are still ≈ 1.1k over the device, and routing realistically wants ≤ 90% (≈ 18.7k), so about
3k more has to come from reviewing the remaining blocks (video, disk emulation, CPU glue).

## 12. Validation plan

1. **SRAM PHY bring-up on the board.** A small test core: march and random-data tests at 80 MHz with 2-clock reads
   and writes. Sweep the read-capture phase (MMCM fine phase shift) to measure the real margin; fall back to 3-clock
   writes if needed.
2. **Display equivalence in simulation.** `vidcont` with the old memory system vs `vidcont` with the new one in
   Vivado's simulator, fed the same register settings and GVRAM/TVRAM contents: compare the RGB output pixel for
   pixel. Cover every mode in section 5, independent and equal scrolls, scrolls not a multiple of 4, fast clear and
   raster copy.
3. **CPU-access equivalence.** Random CPU/DMA access streams in every GVRAM mode against a reference model of the
   canonical layout: compare read data and the final memory image.
4. **Bandwidth instrumentation on the board:** the urgent-slot and worst-CPU-wait counters (section 7) while running
   real software, especially text scrolling (raster copy) and 65,536-colour graphics.

## 13. To check

- [x] 1024 × 1024 mode: `vidcont` uses port 0 only (g1-g3 are disabled when `memres` = 1) and selects the nibble
      itself, so port 0 gets whole canonical words (all 4 banks).
- [ ] `X68mmapCV`'s canonical GVRAM address and nibble-mask encoding in each mode, to pin down the CPU translator.
- [ ] The ISSI ‑10 datasheet values: tSD, tHD, tHZOE, tDOE, tOHA.
- [x] That the firmware's boot core can write SRAM pages 128-255 on the KS3: yes, and the byte order is little-endian
      (section 10).
- [x] SRAM interface margins on the board: 2-clock reads and writes at 80 MHz error-free, read window ≤ 12.5 to
      36.7 ns (section 3).
- [x] 1-clock reads at 80 MHz: work on this board, window 12.23-22.29 ns (section 3); kept as an option with
      start-up calibration, not the baseline.
- [ ] The `boot.rom` layout (CG ROM at offset 0, IPL ROM at offset 0xE0000).
- [ ] Whether slower raster copy is visible in real software (section 6).
- [ ] Video output, separate from memory: the X68000's 31 kHz modes run at about 55 Hz, which HDMI sinks may refuse.
      There is no SRAM left for a frame buffer, so HDMI needs a line-locked approach, or the port uses VGA output.
