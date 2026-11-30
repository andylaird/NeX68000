# X68000 MIDI OUT adapter for the ZX Spectrum Next

A small card for the Next's expansion edge connector that gives the X68000 core's MIDI board (switched on with
`midi=on` in `core.cfg` or the disk menu's OPTIONS page) a standard 5-pin DIN **MIDI OUT** socket.
Core side: `docs/x68000-next-midi.md`.

```
  +5 V (edge 3B) --[R1 220R]-- DIN pin 4
  A15  (edge 1A) --[R2 220R]-- DIN pin 5        the core's MIDI out, 5 V through the Next's 74LVX4245 and 100 R
  GND  (edge 6B, 7B) --------- DIN pin 2
```

All other edge contacts have pads (the connector's tails are soldered to them for strength) but connect to nothing.

## Files

| File | |
|---|---|
| `X68K-NEXT-MIDI-OUT-gerbers.zip` | Gerbers (copper, mask, silkscreen top and bottom, outline) and Excellon drills (PTH, NPTH): upload this to the board maker |
| `bom.csv` | Parts |
| `preview_top.png`, `preview_bottom.png` | The layout, as the generator draws it |
| `render_top.png`, `render_bottom.png` | The Gerbers as an independent reader (gerbonara) renders them |
| `make_board.py` | Generates everything above (`python make_board.py`; needs Pillow and matplotlib, gerbonara for the renders) |

## Ordering

2 layers, 76.2 x 34 mm, **1.6 mm** thick (to suit straddle-mount edge connectors), any finish (HASL is fine), any
colour. Smallest feature: 0.6 mm tracks, 0.8 mm holes, 0.49 mm clearance (the generator's check, conservative).

## Parts

| Ref | Qty | Part |
|---|---|---|
| J3 | 1 | Female card-edge connector, 2 x 28 way, 0.1 in pitch, straddle mount for 1.6 mm PCB: a Spectrum expansion connector (retro suppliers sell them as "ZX Spectrum edge connector"; often cut down from a longer one) |
| J1 | 1 | 5-pin 180 degree DIN socket, right angle, PCB mount: Pro Signal PSG03463 (Farnell / CPC). The footprint is that part's, from TuDo-Makerspace's MIDI-Breakouts board, which was built and used with it |
| R1, R2 | 2 | 220 ohm, 0.25 W, axial, 10.16 mm (0.4 in) lead spacing |
| J2 | (0) | Optional 1 x 3 header, 0.1 in: wire a panel-mount DIN socket here instead of J1 (J2-1 to DIN pin 4, J2-2 to pin 2, J2-3 to pin 5) |
| - | (2) | Optional M3 nylon spacers as feet under the far corners |

## Assembly

1. **The key.** Pull contact 5 out of both rows of the edge connector (or cut it off flush) and push a sliver of
   1.6 mm PCB or plastic into position 5 as a key. Position 5 is marked KEY on the board. Spectrum peripherals always
   have this key, and it is what keeps the card from going on one contact out or the wrong way up.
2. **The edge connector.** Slide the board's edge between the connector's two rows of tails, with the board's top
   (the labelled side, "TOP = A15 SIDE") against the row that faces up. Line up position 1 (A15) and the key, then
   solder every tail on both sides.
3. R1, R2, then J1 (or J2 and an off-board socket).

## Before plugging in

With a meter, before the card ever goes on the Next:

- A15 pad (top, position 1) to DIN pin 5: 220 ohm. +5 V pad (bottom, position 3) to DIN pin 4: 220 ohm. GND pads
  (bottom, positions 6 and 7) to DIN pin 2: 0 ohm.
- No short between any two neighbouring contacts of the edge connector, top or bottom, especially +5 V (bottom 3)
  to its neighbours.

**The orientation check.** Power the Next off. The card goes on with its **top side up**, the key in the connector
meeting the slot in the Next's edge. If the key only lines up with the card upside down, don't plug it in: the
board's left-right orientation would be wrong for your Next (two tested Spectrum plug-in boards and the Spectrum
pinout agree on it, but it is the one thing not checked on a Next). Never plug or unplug it with the Next on.

The core leaves the connector exactly as the Next core does with its expansion bus off until MIDI is switched on;
with MIDI on, the bus is held idle (no MREQ, IORQ, RD, WR) and only A15 changes. See `docs/x68000-next-midi.md`.

## Test

`midi=on` in `/MACHINES/X68000/core.cfg` (or OPTIONS in the disk menu, then reset). A game with MIDI board support
(for example from midiori's tested list: Street Fighter II, Final Fight, Akumajou Dracula) set to MIDI, and an MT-32,
SC-55 or a USB-MIDI interface on J1. A MIDI device's activity light flickering at start-up is the core's active
sensing or the game's initialisation.
