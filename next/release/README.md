# Sharp X68000 for the ZX Spectrum Next (KS3) — 1.2

The Sharp X68000 computer, on the ZX Spectrum Next. It is the [MiSTer X68000 core](https://github.com/MiSTer-devel/X68000_MiSTer)
(itself a port of Puu-san's X68000 FPGA core) made to fit the Next's FPGA and memory, with the Next's own keyboard,
joystick ports, SD card, VGA and HDMI.

It boots Human68k from floppy and hard disk images and runs games, with sound. Please report problems.

The emulated X68000 has **2 MB of main memory**: all that fits in the Next's SRAM beside the video memory and ROMs.
Software that needs more memory won't run.

## What you need

- A **ZX Spectrum Next with the Issue 5 board** (KS3, Artix-7 XC7A35T FPGA) and its KS3
  firmware. Earlier boards (Issue 2 and 4) have a smaller FPGA and cannot run this core.
- An SD card with the Next's normal distribution on it.
- The X68000's **IPL ROM** and **CG (font) ROM**, from an X68000 you own (see below). No ROMs are included here.
- Disk images: 2HD floppies as `.XDF` (or `.DIM`), a SCSI hard disk as `.HDS` and/or a SASI hard disk as `.HDF`.
- Optional: Mega Drive 3- or 6-button pads (or Atari-style joysticks), a PS/2 keyboard and/or mouse, a VGA monitor or an
  HDMI display, a MIDI adapter on the expansion connector.

## 1. Install the core

Copy this repository's `MACHINES/X68000` folder to the SD card, as `/MACHINES/X68000`. It contains:

| File | |
|---|---|
| `core3.bit` | The core |
| `core.cfg` | What the Next's firmware loads and asks for when the core starts, and the core's settings |
| `SRAM.DAT` | The X68000's battery-backed settings memory (the core saves to it) |
| `core.nxi` | The picture of the X68000 the Next's firmware shows for the core |
| `FDD/` | Put floppy images here |
| `HDD/` | Put hard disk images here |

## 2. Add the ROMs

Copy two files from a real X68000 (any model with a 68000 CPU, not the X68030) into `/MACHINES/X68000`, named exactly
as here:

| File | Size | Contents |
|---|---|---|
| `IPLROM.DAT` | 128 KB (131,072 bytes) | The IPL ROM: the boot ROM (BIOS) |
| `CGROM.DAT` | 768 KB (786,432 bytes) | The CG ROM: the character fonts |

They go in as dumped: no conversion. If your IPL ROM dump has another name (for example `IPLROMXV.DAT` from an
X68000 XVI), rename it to `IPLROM.DAT`.

## 3. Add disk images

- **Floppies:** `.XDF` (raw 2HD images, 1,261,568 bytes) or `.DIM` files in `/MACHINES/X68000/FDD/`.
- **Hard disk:** a SCSI hard disk image (`.HDS`) in `/MACHINES/X68000/HDD/`. The core loads the SxSI driver for it by
  itself, so a bootable Human68k hard disk image boots with no floppy.
- **SASI hard disk:** a SASI hard disk image (`.HDF`, the X68000's original 10 / 20 / 40 MB drives) in the same
  `HDD/` folder. The X68000 boots from it with no driver. You can use an `.HDF` and an `.HDS` together.
- **Names:** short (8.3) names only, for example `GAME01.XDF`. The Next's firmware doesn't show long file names.
- **Fragmentation:** an image may be in at most 16 pieces on the card (floppies) or 32 (hard disks). Images copied onto
  a freshly formatted card are in one piece. If an image is refused, copy it again (or defragment the card).
- Up to 80 images per folder appear in the Next's file selector; the disk menu (below) lists up to 256.
- The Next's file selector shows **every** file in the folder, of any type. If you pick one that isn't an image for
  that drive (`.XDF` / `.DIM` for a floppy, `.HDS` for the SCSI disk, `.HDF` for the SASI disk), the drive is left
  empty. Keeping only images in `FDD/` and `HDD/` keeps the lists short.

## 4. Start it

Install the core in a slot as for any extra core: hold **C** during a hard reset to open the Next's cores menu,
press SPACE on a free slot, pick **Sharp X68000 1.2**, ENTER to install it, then ENTER to run it. (After you
replace `core3.bit` with a newer one, the menu offers to update the slot.) From NextBASIC, `.CORE X68000` starts it too.

The firmware then asks for four images in turn: **floppy disk 0**, **floppy disk 1**, **SCSI hard disk** and
**SASI hard disk**. Pick one with the cursor keys and ENTER, or press **SPACE** to leave that drive empty.

The X68000 boots from floppy 0 if it has a disk, otherwise from the SASI hard disk, then the SCSI one. With none, it
shows the "insert a disk" screen.

## 5. Changing floppies: the disk menu

Press the Next's **DRIVE** button (or **EXTEND + SYMBOL SHIFT + D**) to open the disk menu over the picture. The X68000
keeps running while it is open.

| Next keys | Pad | |
|---|---|---|
| ↑ / ↓ | up / down | Move |
| ← / → | left / right | A page up / down |
| SPACE | C | DRIVE 0 → DRIVE 1 → OPTIONS |
| ENTER | A | Insert the image (or eject, on "(eject)") and close; on OPTIONS, change the setting |
| BREAK | B | Close (so do the DRIVE button and EXTEND + SYMBOL SHIFT + D) |

The list shows the `.XDF` and `.DIM` images in `FDD/`. The hard disk is chosen when the core starts.

## 6. Keyboard and joypads

**PS/2:** a PS/2 keyboard, a PS/2 mouse, or both through a splitter (either way round) in the Next's PS/2 port. The
core finds out what is plugged in when it starts and on every reset: plug devices in before starting it (or press
reset after plugging in). The mouse is the X68000's mouse.

The Next's keyboard works as an X68000 keyboard, alongside a PS/2 keyboard (both can be used at once).

| Next | X68000 |
|---|---|
| Letters, digits, ENTER, SPACE, cursor keys, `;` `"` `,` `.` | The same keys |
| CAPS SHIFT | SHIFT |
| GRAPH | CTRL |
| BREAK | ESC |
| DELETE / EDIT | BS / TAB |
| CAPS LOCK | CAPS |
| TRUE VIDEO / INV VIDEO | XF1 / XF2 |

**SYMBOL SHIFT + key** gives the symbol printed on the keycap:

| Key | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 0 |
|---|---|---|---|---|---|---|---|---|---|---|
| Gives | `!` | `@` | `#` | `$` | `%` | `&` | `'` | `(` | `)` | `_` |

| Key | R | T | Y | U | I | O | P | A | S | D | F | G | H | J | K | L |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Gives | `<` | `>` | `[` | `]` | `@` | `;` | `"` | `~` | `\|` | `\` | `{` | `}` | `^` | `-` | `+` | `=` |

| Key | Z | X | C | V | B | N | M |
|---|---|---|---|---|---|---|---|
| Gives | `:` | `¥` | `?` | `/` | `*` | `,` | `.` |

The X68000 shows `\` as `¥`: it is Human68k's path separator, so `A:\` is Sym+Z, Sym+X (or Sym+D). Sym+Q, W, E do
nothing.

**EXTEND + key:**

| EXTEND + | X68000 key |
|---|---|
| 1 … 0 | F1 … F10 |
| Q W E R T | XF1 … XF5 |
| O / P | OPT.1 / OPT.2 |
| ↑ ↓ ← → | ROLL UP, ROLL DOWN, HOME, CLR |
| DELETE / EDIT / BREAK | DEL / INS / BREAK |
| U / H / C | UNDO / HELP / COPY |
| K / X / Z | Kana / hiragana / zenkaku |
| A / S / D / F | Romaji / kigou / touroku / code input |
| ENTER | Keypad ENTER |
| CAPS LOCK | Keypad mode on / off |
| SYMBOL SHIFT + D | The disk menu (as the DRIVE button) |

**Keypad mode:** the digits, ENTER, `.` and `,`, and Sym + K J B V L M N (`+ - * / = . ,`) send the numeric keypad's
keys, for games that read the keypad. Keys repeat at the rate the X68000 sets, except SHIFT, CTRL, OPT.1/2 and the
lock keys.

**Joypads:** Mega Drive pads or Atari-style joysticks in either joystick port. Choose what each port behaves as (games
expect different pads):

| EXTEND + SYMBOL SHIFT + | Port 1 | Port 2 |
|---|---|---|
| 2-button (A, B; the default) | 1 | 5 |
| Mega Drive 3-button | 2 | 6 |
| Magical 6-button (for example Garou Densetsu 2) | 3 | 7 |
| Capcom 6-button, CPSF-MD (for example Street Fighter II) | 4 | 8 |

## 7. Settings

The disk menu's **OPTIONS** page changes these while the core runs. The menu doesn't save them: to make a setting
permanent, put the line in `core.cfg` (remove the `;` in front of the example lines there).

| Setting | `core.cfg` | Starts as |
|---|---|---|
| HDMI SOUND | `hdmi=hdmi` (picture and sound) or `hdmi=dvi` (picture only) | The Next's own HDMI sound setting |
| MIDI OUT | `midi=on` or `midi=off` | Off |
| CPU TURBO | `turbo=on` or `turbo=off` | Off |

**CPU TURBO** runs the 68000 at 20 MHz instead of 10 MHz; everything else (sound, timers, video) keeps its speed.
It makes slow software faster, but games that time themselves by the CPU's speed run too fast or misbehave: turn it
off for those. It takes effect at once, without a reset.

The X68000's own settings (memory size, boot device, key repeat, a hard disk's SxSI driver; also games' saves) live in
its battery-backed memory. Leave the memory size at 2 MB (the core's default): `SWITCH.X` can set a larger size,
but there is no memory there and software that uses it will fail. The core saves it to `SRAM.DAT` two seconds after the X68000 changes it, and loads it at
start-up. **When you update the core, don't overwrite your `SRAM.DAT`** (or your `core.cfg`).

## 8. Video

- **VGA:** every X68000 mode is shown at 31 kHz, so a normal PC VGA monitor works. The 15 kHz modes most games use
  are line-doubled, and the 24 kHz modes are converted.
- **HDMI:** the same picture, at the X68000's own frame rate (about 55 Hz in 31 kHz modes, 61 Hz in 15 kHz ones), with
  sound, reported as 4:3. Most PC monitors take this; some TVs only accept exactly 50 or 60 Hz and will show nothing.
  The picture drops out for a moment when the X68000 changes mode.
- **DVI monitor:** HDMI's sound packets show up as noise on a DVI-only monitor. Turn HDMI SOUND off (`hdmi=dvi`). The
  Next can't detect the display type by itself.

## 9. MIDI

The X68000's MIDI board (as used by many games to play music on a Roland MT-32, SC-55 or other module) is available
as **MIDI out** on the Next's **expansion connector** (the edge at the back). It is **off** by default: turn on
MIDI OUT in the disk menu or with `midi=on`, then reset (games look for the board when they start), and set the game
to MIDI.

You need a small adapter on the expansion connector. A ready-to-make design (Gerbers, parts list, assembly and checks)
is in [next/hw/midi_adapter](next/hw/midi_adapter/README.md). The signal is on edge pin 1A (A15), at 5 V:

```
  +5 V (edge 3B) --[220 ohm]-- DIN pin 4
  A15  (edge 1A) --[220 ohm]-- DIN pin 5
  GND  (edge 6B) ------------- DIN pin 2
```

With MIDI off, the core leaves the expansion connector exactly as the Next's own core does with its expansion bus
off, so a Spectrum peripheral left plugged in is safe. With MIDI on, the bus is held idle and only A15 changes.
MIDI in is not supported.

## Not (yet) supported

- More than 2 MB of main memory.
- The real-time clock: the X68000's clock starts at its default date each time.
- MIDI in, the X68000's 24 MHz / 68030 models, and D88 floppy images.
- Only one SCSI hard disk (the first SCSI ID), and one SASI hard disk.

## Troubleshooting

| What you see | Why, and what to do |
|---|---|
| Nothing on screen, or "error" text on a blank screen | Check `IPLROM.DAT` (128 KB) and `CGROM.DAT` (768 KB) are in `/MACHINES/X68000`, with those names |
| The "insert a disk" screen | No bootable disk chosen: open the disk menu and insert one, or restart the core and pick images |
| "CAN'T USE THAT IMAGE" in the disk menu | The image is in too many pieces on the card: copy it again, or defragment |
| A drive is empty although you picked a file at start-up | The file isn't an image for that drive (its extension: see section 3), or it is in too many pieces |
| Noise in the HDMI picture's borders on a monitor | A DVI monitor: set `hdmi=dvi` |
| A game has no music on its MIDI setting | MIDI OUT is off (default): turn it on and reset; check the adapter |
| Settings lost after updating | `SRAM.DAT` was overwritten by the release's empty one |

## More

- [BUILDING.md](BUILDING.md): building the core from source.
- [CREDITS.md](CREDITS.md): the projects this is built on, and their licences.

## Licence

Copyright (C) 2026 Andy Laird (the port to the Next).

GNU General Public License v3.0 (see [LICENSE](LICENSE)), as the MiSTer core it is built on. Third-party parts and
their licences are listed in [CREDITS.md](CREDITS.md).

The X68000's ROMs are copyrighted and are not included. Use ROMs from a machine you own.
