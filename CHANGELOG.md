# Changelog

## 1.0

- `core.nxi`: a picture of the X68000 for the Next's firmware to show for the core.
- The core itself (`core3.bit`) is the 1.0 Beta's.

## 1.0 Beta

First release.

- The MiSTer X68000 core (commit `4ed1454`) on the ZX Spectrum Next KS3 (Issue 5, XC7A35T): all of the X68000's
  memory in the Next's 4 MB SRAM, a smaller DMA controller, the IKAOPM FM synthesiser.
- Disks from the SD card: XDF / DIM floppies in two drives and an SxSI hard disk (HDS), chosen when the core starts;
  floppies changed from the disk menu (DRIVE button). Fragmented images are followed.
- The battery-backed SRAM saved to `SRAM.DAT`.
- The Next's keyboard as an X68000 keyboard, Mega Drive pads in MiSTer's four pad modes.
- PS/2 keyboard and mouse: either alone or both on a splitter, either way round (detected at start and reset).
- VGA at 31 kHz for every X68000 mode (15 and 24 kHz modes converted); HDMI with sound (or plain DVI), reported 4:3.
- MIDI out on the expansion connector (off by default), with a matching adapter board design.
- Settings in `core.cfg` and on the disk menu's OPTIONS page.
