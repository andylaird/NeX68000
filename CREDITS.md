# Credits and licences

**X68000 for the ZX Spectrum Next:** the port to the Next (the board top level and memory system, the disk
controller and its firmware, video conversion and HDMI, keyboard, joypads, PS/2 detection, the disk menu, MIDI, the
build scripts and the MIDI adapter board) by **Andy Laird**. Copyright (C) 2026 Andy Laird.

This port is distributed under the GNU General Public License v3.0 ([LICENSE](LICENSE)), the licence of the MiSTer
X68000 core it builds on. The bitstream (`MACHINES/X68000/core3.bit`) is built from this repository's sources together
with the projects below; [BUILDING.md](BUILDING.md) gives the exact versions, which together are its complete source.

## Built on (fetched at build time, not included here)

| Project | Used for | Licence |
|---|---|---|
| [MiSTer X68000 core](https://github.com/MiSTer-devel/X68000_MiSTer), the MiSTer port of [Puu-san's X68000 FPGA core](http://fpga8801.seesaa.net/category/24786679-1.html), and its contributors | The X68000 itself: CPU, video, sound, disks, peripherals. Commit `4ed1454` | GPL-3.0 |
| [fx68k](https://github.com/ijor/fx68k) by Jorge Cwik (in the MiSTer core) | The 68000 CPU | GPL-3.0 |
| IKAOPM by ika-musume (in the MiSTer core) | The YM2151 FM sound chip | As distributed with the MiSTer core |
| [learn-fpga](https://github.com/BrunoLevy/learn-fpga) by Bruno Levy: FemtoRV32 Quark | The disk controller's RISC-V CPU. Commit `f5ada24` | BSD 3-Clause |

## Included, derived from other work

| Here | From | Licence |
|---|---|---|
| `next/rtl/x68k_midi.sv` | A SystemVerilog port of [midiori](https://github.com/tdaede/midiori) v2's gateware by Thomas Daede (reduced YM3802 MIDI controller) | midiori: CC0 1.0 |
| `next/vivado/issue5_pins.xdc` | Pin locations and I/O settings from the [ZX Spectrum Next FPGA core](https://gitlab.com/SpectrumNext/ZX_Spectrum_Next_FPGA) (`zxnext_pins_issue5.xdc`, core 3.02.03); the expansion bus's idle states follow its `zxnext_top_issue5.vhd` | GPL-3.0 |
| `next/hw/midi_adapter` | The DIN socket's hole pattern is the Pro Signal PSG03463's, as in [TuDo-Makerspace's MIDI-Breakouts](https://github.com/TuDo-Makerspace/MIDI-Breakouts) footprint (built and used with that part). The edge connector's orientation was checked against [linker3000's ZX Spectrum Breakout Board](https://codeberg.org/linker3000/ZX-Spectrum-Breakout-Board) and the [ZX Breakout](https://spectrum.alioth.net/doc/index.php/ZX_Breakout) (no design files copied) | GPL-3.0 (here) |

## References

- The ZX Spectrum Next schematics (Issue 4) and the KS3 firmware's documentation, for the board's wiring (expansion
  buffers, joystick ports, HDMI) and the `core.cfg` format.
- The MIDI specification's 5 V MIDI OUT circuit.

## Not included

- **X68000 ROMs** (IPL, CG): copyrighted by their owners. Users supply their own (see [README.md](README.md)).
- The Next's KS3 firmware.
- Disk images.
