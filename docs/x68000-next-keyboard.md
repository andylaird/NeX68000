# X68000 on the ZX Spectrum Next KS3: keyboard and joypads

The Next's built-in keyboard works as an X68000 keyboard, alongside a PS/2 keyboard (both can be used at once).

**PS/2 keyboard and mouse:** a keyboard, a mouse, or both through a splitter, either way round, in the Next's PS/2
port. Before the X68000 starts (and on every reset) the board top resets whatever is on each of the port's two pin
pairs (the main one, and pins 6 and 2 that a splitter uses) and tells them apart by the answer: a keyboard sends AA,
a mouse AA and then its ID, 00 (`next/rtl/x68k_ps2probe.sv`; verified by `next/sim/ps2/run_ps2.ps1`). The keyboard's
pair goes to the core's keyboard converter and the mouse's to its mouse converter (SCC, the X68000's mouse port).
Plug devices in before starting the core, or press reset after: PS/2 isn't hot-pluggable.
Implementation: `next/rtl/x68k_nextkbd.sv` (matrix scan and key map) sends X68000 key codes straight into the core's
keyboard converter (`KBCONV`, patched by `next/tools/patch_kbconv.py`).

## Plain keys

| Next key | X68000 key |
|---|---|
| Letters, digits, ENTER, SPACE, cursor keys | The same keys |
| `;` `"` `,` `.` | Those characters |
| CAPS SHIFT | SHIFT |
| GRAPH | CTRL |
| BREAK | ESC |
| DELETE | BS |
| EDIT | TAB |
| CAPS LOCK | CAPS |
| TRUE VIDEO / INV VIDEO | XF1 / XF2 |

## SYMBOL SHIFT + key: the symbol on the keycap

| Key | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 0 |
|---|---|---|---|---|---|---|---|---|---|---|
| Gives | `!` | `@` | `#` | `$` | `%` | `&` | `'` | `(` | `)` | `_` |

| Key | R | T | Y | U | I | O | P | A | S | D | F | G | H | J | K | L |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Gives | `<` | `>` | `[` | `]` | `@` | `;` | `"` | `~` | `\|` | `\` | `{` | `}` | `^` | `-` | `+` | `=` |

| Key | Z | X | C | V | B | N | M |
|---|---|---|---|---|---|---|---|
| Gives | `:` | `¥` | `?` | `/` | `*` | `,` | `.` |

- The X68000 shows `\` as `¥`: it is Human68k's path separator, so `A:\` is Sym+Z, Sym+X (or Sym+D).
- Sym+Q, W, E (`<=` `<>` `>=` on the keycaps) do nothing.

## EXTEND + key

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
| SYMBOL SHIFT + 1 … 4 | Joystick port 1 type (below) |
| SYMBOL SHIFT + 5 … 8 | Joystick port 2 type |
| SYMBOL SHIFT + D | The disk menu (as the DRIVE button) |

**Keypad mode:** the digits, ENTER, `.` and `,`, and Sym + K J B V L M N (`+ - * / = . ,`) send the numeric keypad's
keys, for games that read the keypad.

Keys repeat at the rate the X68000 sets (Human68k's key repeat settings), except SHIFT, CTRL, OPT.1/2 and the lock keys.

## Joypads

Mega Drive 3- and 6-button pads (and Atari-style joysticks) in the Next's two joystick ports. Each port can act as one
of MiSTer's X68000 pad types (default: 2-button):

| EXTEND + SYM + | Type | Buttons |
|---|---|---|
| 1 (port 2: 5) | 2-button | A, B; START = left + right, MODE = up + down (the X68000 pads' convention) |
| 2 (6) | Mega Drive 3-button | A, B, C, START, as a Mega Drive pad on the X68000 |
| 3 (7) | Magical 6-button | Garou Densetsu 2 |
| 4 (8) | Capcom 6-button (CPSF-MD) | Street Fighter II |

The pad's A, B, C, X, Y, Z are MiSTer's buttons 1-6 in that order.

## The disk menu

The Next's **DRIVE button** (or EXTEND + SYMBOL + D) opens a menu over the picture to change floppies: both drives
with their images, and the `.XDF` / `.DIM` images in the card's `/MACHINES/X68000/FDD/` folder.

| Key | Pad | Action |
|---|---|---|
| ↑ / ↓ | up / down | Move (pads repeat when held) |
| ← / → | left / right | A page up / down |
| SPACE | C | Drive 0, drive 1, OPTIONS in turn |
| ENTER | A | Insert the image (or eject, on "(eject)") and close; on OPTIONS, change the setting |
| BREAK | B | Close (so do the DRIVE button and EXTEND + SYMBOL + D) |

While the menu is open, keys and pads go to it, not to the X68000; the X68000 keeps running and its disk accesses
are still served.

The OPTIONS page has two settings (not saved; `core.cfg` sets their starting values):

| Setting | Start | `core.cfg` |
|---|---|---|
| HDMI SOUND | the Next's own HDMISound setting (CONFIG.INI `hdmisound`) | `hdmi=dvi` (off: plain DVI, for a DVI monitor) / `hdmi=hdmi` |
| MIDI OUT | off | `midi=on` / `midi=off` (the MIDI board, out on the expansion connector: docs/x68000-next-midi.md) |

Software looks for the MIDI board when it starts: reset, or restart the game, after changing MIDI OUT.
