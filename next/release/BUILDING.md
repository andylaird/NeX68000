# Building the X68000 core for the ZX Spectrum Next

This repository holds only the Next port's own sources. The X68000 core itself is the unmodified
[MiSTer X68000 core](https://github.com/MiSTer-devel/X68000_MiSTer), fetched separately: the build patches copies of
some of its files (scripts in `next/tools/`) and generates the Next's top level from its, so its source stays as
published.

## Requirements

- **AMD Vivado** (tested with 2025.2), with Artix-7 support. The free edition (Vivado ML Standard) covers the
  XC7A35T.
- **Python 3** (the scripts use only the standard library).
- **A RISC-V GCC** for the disk controller's firmware: `riscv64-unknown-elf-gcc` (RV32I; any recent riscv-gnu-toolchain
  or a distribution package such as Debian's `gcc-riscv64-unknown-elf`). On Windows the build runs it in **WSL**
  (`wsl sh next/fw/build.sh`); elsewhere natively.
- **git**, to fetch the two dependencies.

## Dependencies

From the repository's root:

```
git clone https://github.com/MiSTer-devel/X68000_MiSTer.git upstream
git -C upstream checkout 4ed1454d6ae6e04249e46a5cfe269399f307c9cc

git clone https://github.com/BrunoLevy/learn-fpga.git next/third_party/learn-fpga
git -C next/third_party/learn-fpga checkout f5ada24ae6cca67d99889daec2c4ee44a6e59417
```

- `upstream/`: the MiSTer X68000 core, at the commit this release was made from. Other commits may need the patch
  scripts updating (each fails loudly if the text it patches isn't found).
- `next/third_party/learn-fpga/`: Bruno Levy's learn-fpga, for the FemtoRV32 Quark CPU in the disk controller
  (only `FemtoRV/RTL/PROCESSOR/femtorv32_quark.v` is used).

## Build

```
vivado -mode batch -nojournal -source next/vivado/build.tcl
```

About half an hour. The script builds the firmware, writes the patched upstream files and the Next top level into
`next/build/`, makes the source list and memory files (`synth/tools/prepare.py`, into `synth/build/`), then
synthesises, places and routes. Results:

- `next/build/card/machines/x68000/core3.bit`: the core.
- `next/build/impl/`: reports (`timing.rpt`, `utilization.rpt`, `utilization_hier.rpt`) and the routed checkpoint.

The build checks that no clock is used as logic data ("clock-as-data check: 0") and prints "BUILD DONE". 1.0 Beta:
19,461 of 20,800 LUTs, 47 of 50 block RAM tiles, all timing met.

`-tclargs debug` builds a diagnostic variant: the HDMI output shows a debug screen (CPU, memory, disk and keyboard
state) and the VGA picture gets a status strip.

To make an SD card folder next to the built `core3.bit`: `python next/tools/make_card.py --ipl IPLROM.DAT --cg CGROM.DAT`
checks your ROM dumps and copies them in (as `IPLROM.DAT` and `CGROM.DAT`, unchanged), with `core.cfg` and `SRAM.DAT`.

## What the build changes in the MiSTer core

| Script | Change |
|---|---|
| `next/tools/make_top.py` | The Next's `X68K_top`: the SDRAM / DDR memory controllers replaced by `next/rtl/x68k_sram_mem.sv` (all of the X68000's memory in the Next's 4 MB SRAM); the Next keyboard's input; bus error for absent ROM areas; clock enables instead of gated clocks |
| `next/tools/patch_dma1ch.py` | The DMA channel with one adder per register (same results, 2,000 fewer LUTs) |
| `next/tools/patch_diskemu_nod88.py` | No D88 floppy support (it doesn't fit) |
| `next/tools/patch_diskemu_xdf_sram.py` | The battery-SRAM transfer runs while the 68000 is held in reset |
| `next/tools/patch_vcreg_rdmux.py` | A smaller register read multiplexer in the video controller |
| `next/tools/patch_fx68k_nanorom.py` | The 68000's nanocode ROM in block RAM |
| `next/tools/patch_kbconv.py` | The keyboard converter takes the Next keyboard's codes; doesn't hang without a PS/2 keyboard |
| `next/tools/patch_ram_style.py` | Which memories go to block RAM and which to LUTs |
| `next/tools/patch_sramdefault.py` | The battery SRAM's defaults: 2 MB, no ROM boot |
| `synth/tools/prepare.py`, `synth/compat/` | Vivado stand-ins for Intel's `altsyncram`, the source list from the core's `.qip` files, memory initialisation files |

The Next's own parts are in `next/rtl/` (board top, SRAM memory system, scan converter, HDMI, disk controller and its
firmware in `next/fw/`, keyboard, joypads, disk menu overlay, MIDI controller) and documented in `docs/`.

## Simulations

Unit testbenches for Vivado's simulator (`xsim`), as PowerShell scripts: `next/sim/*/run_*.ps1` (Vivado from
`$env:XILINX_VIVADO` or the PATH). Among them: the SRAM memory system (`next/sim/run_sim.ps1`), the disk controller
with its firmware against an SD card model (`next/sim/disk/run_disk.ps1 -Fat fat32|fat16`, after
`python next/sim/disk/make_card_image.py fat32|fat16`), the keyboard, the overlay, the scan converter, the MIDI
controller and the DMA patch's equivalence.

## The MIDI adapter

`next/hw/midi_adapter/make_board.py` generates the adapter's Gerbers, drill files, BOM and previews (Pillow and
matplotlib; gerbonara for the independent renders).
