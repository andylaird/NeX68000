# X68000 on the ZX Spectrum Next KS3: disk images from the SD card

The core's disk emulation (floppies through the XDF path, SxSI hard disks, battery-SRAM save) was written for MiSTer,
whose ARM side serves disk sectors over `hps_io`. On the Next there is no ARM: a small RISC-V controller in the FPGA
finds the images on the SD card and serves the same interface. It will also run the disk-swap menu.

## 1. What the core expects (MiSTer's `hps_io` disk interface)

Eight slots (X68000.sv's `CONF_STR`), on the 40 MHz system clock:

| Slot | Drive | Image | Next build |
|---|---|---|---|
| 0, 1 | FDD0, FDD1 | XDF (raw 1,261,568-byte 2HD), DIM | yes |
| 2 | SASI hard disk | HDF | not now |
| 3 | battery-backed SRAM (16 KB) | RAM | yes: `/MACHINES/X68000/SRAM.DAT`, loaded at start, saved on change |
| 4-7 | SxSI hard disks 1-4 | HDS | slot 4 (one disk; boots, see §5); more later |

- **Mount:** `mist_imgsize` (64-bit, shared by all slots) holds the image size while `mist_mounted[i]` is high
  (MiSTer holds it ~0.4 s after selection; `mist_readonly[i]` with it).
- **Read:** the core puts the 512-byte sector number on `mist_lba` and raises `mist_rd[i]`. The server raises
  `mist_ack[i]`, writes the 512 bytes into the core's buffer (`mist_buffaddr` 0-511, `mist_buffdout`, a
  `mist_buffwr` pulse per byte), then drops `mist_ack[i]`.
- **Write:** as a read, with `mist_wr[i]`, the server reading the core's buffer through `mist_buffaddr` and
  `mist_buffdin` (one clock later).

## 2. What the KS3 firmware leaves in SRAM (`core.cfg`)

From the firmware source (`src/firmware/app/src/cores.c`):

```
userfile=FDD,Floppy disk 0,249,2,0      ; flag bit 1: write the chosen 8.3 name, don't load the file
userfile=FDD,Floppy disk 1,249,2,16
userfile=HDD,SCSI hard disk,249,2,32
config=248,0
```

- Each chosen name is written as the FatFs short name (`NAME.EXT`, upper case, zero-padded to 16 bytes) at page 249
  plus the offset. Nothing is written for a picker the user skipped.
- The config block (256 bytes at page 248): +0 the Next's settings (video timing, scandoubler, 50/60 Hz, PS/2
  mode, ...), **+16 one byte per `userfile` line, 1 = a file was chosen**, **+32 the core's path,
  `/MACHINES/<dir>/`**, zero-terminated. It is written last.
- Byte order as for the ROMs: byte 2n in the low half of SRAM word n. Pages 248-255 are the SRAM's spare 128 KB
  (word 1F0000-1FFFFF), which nothing else uses.

## 3. The disk controller (`next/rtl/x68k_disk.sv`)

- **CPU:** FemtoRV32 Quark (RV32I, BSD-3, `next/third_party/learn-fpga`): 438 LUTs, 102 FFs on the XC7A35T
  (measured). Gracilis (RV32IMC) was 1,322 LUTs: compressed code doesn't pay for itself here.
- **RAM:** 8 KB of block RAM (2 tiles), code and data, initialised from the firmware at build time. The second port
  belongs to the SPI block engine, which reads sectors into it for the CPU (FAT, directories).
- **SPI:** SD card 0 (`sd_cs0_n`), mode 0; about 400 kHz until the card is initialised, then 10 MHz (20 MHz failed on the board: MISO came back too late to sample half a period after the edge). The CPU does
  the command phase byte by byte; the block engine moves a sector's 512 data bytes between the card and either the
  CPU's RAM or the core's disk buffer (directly, through `mist_buff*`), at the SPI rate (~2.4 MB/s).
- **SRAM access:** a low-priority port into `x68k_sram_mem` (`aux_*`, a raw SRAM word address), to read the
  firmware's names and config block. Later the menu can use it too.
- **Disk interface:** the CPU sees `mist_rd`, `mist_wr` and `mist_lba` and drives `mist_mounted`, `mist_readonly`,
  `mist_imgsize` and `mist_ack`; the block engine does the byte transfer.
- **Reset:** the 68000 is held in reset until the controller has mounted the chosen images, so the IPL finds them
  on its first look (and an SxSI disk is there for the SxSI driver).

## 4. Firmware (`next/fw/`, C, `riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -Os`, picolibc)

1. SD card init (CMD0, CMD8, ACMD41, CMD58 for SDHC/SDXC block addressing).
2. FAT: MBR partition 1 (or a FAT boot sector at sector 0), FAT16 or FAT32 BPB.
3. Read the config block: which pickers were used, the core path. Walk `/MACHINES/<dir>/<subdir>/` to each chosen
   8.3 name.
4. **Images may be fragmented** (up to 32 pieces each): the firmware follows the cluster chain once at mount and
   keeps a list of extents (runs of consecutive clusters); an image in more pieces, or with a short chain, is refused
   (the drive stays empty, debug code bit 6). No FAT work at run time. Writes go to the image in place (the file size
   never changes, so the FAT is never written).
5. Mount: per chosen image, set the size and raise `mist_mounted[i]`.
6. Serve: poll `mist_rd`/`mist_wr`; range-check the sector against the image; read/write it on the card. Every
   sector read is checked against the card's data CRC (CRC-16, computed by the block engine, register 8040) and read
   again on a mismatch (up to 4 tries; the count of repeats is on the debug screen, row 3).
7. The disk menu (`menu()`): the DRIVE button or EXTEND + SYMBOL + D. The first time, the firmware copies the
   X68000's 8 x 16 font (CG ROM, F3A800) into the overlay (`next/rtl/x68k_osd.sv`) and lists the FDD folder's
   `.XDF` / `.DIM` files into the SRAM's spare page 250 (16 bytes each, up to 256). Inserting remounts the drive as
   at start-up (the core sees a disk change); "(eject)" mounts size 0. Keys: `docs/x68000-next-keyboard.md`.

## 5. Booting

- **Floppy:** the IPL's standard boot order (floppies, SASI, ROM, SRAM) finds the mounted XDF. The battery SRAM's
  defaults are set for this machine (`next/tools/patch_sramdefault.py`: 2 MB, ROM boot address FC0000); the SCSI ROM
  slot FC0000-FDFFFF answers with a bus error, as on a machine without SCSI, so the IPL's ROM-boot probe passes on.
- **SxSI hard disk:** when slot 4 is mounted, the board top pulses the core's `sxsi_inject` (as MiSTer's "Load SXSI
  driver on boot"): the SxSI driver is copied into the battery SRAM while the 68000 is held in reset, and the IPL's
  SRAM boot runs it, which boots the disk. A floppy, if one is chosen too, boots first.

Both work on the board (2026-11-28).

## 6. The battery SRAM

The X68000's 16 KB battery-backed SRAM (ED0000-ED3FFF: memory size, boot order, SxSI driver, games' saves) lives in
the core's block RAM; MiSTer moves it to and from an image through disk slot 3 (`sramcont`, `pSramld` / `pSramst`).

- **Image:** `/MACHINES/X68000/SRAM.DAT`, 16 KB, the X68000's bytes in order. `make_card.py` writes one with the
  core's defaults only if there is none (it holds the machine's settings once in use: copy it to the card once).
- **Load:** at start-up, before the drives are mounted and the 68000 released: the firmware mounts it in slot 3 and
  pulses the load (SRAM_CTRL); the core reads its 32 sectors. sramcont is reset with the disk emulation, not the CPU
  (`next/tools/patch_diskemu_xdf_sram.py`), so it runs while the 68000 is held. An SxSI disk's driver is put into the
  SRAM after this, when its drive is mounted.
- **Save:** the board top sees the 68000 write ED0000-ED3FFF (SRAM_CTRL's flag); 2 s after the last write the
  firmware pulses the save and serves the core's 32 sector writes into the file in place.
- No `SRAM.DAT`: the core starts from its built-in defaults every time, as before.

Settings survive a power cycle on the board (2026-11-28, `core3_release_4_sram.bit`).

## 7. Open points

- [ ] Check on the hardware that the firmware's window for `userfile` / `config` offsets starts at the page (the
      examples use offset 0; the source writes through the 16 KB window that `REG_RAMPAGE` maps).
- [x] Battery-SRAM save (slot 3): `SRAM.DAT` (16 KB, made by `next/tools/make_card.py` with the core's defaults).
- [x] SxSI boot: yes, `sxsi_inject` pulsed when slot 4 is mounted (§5).
