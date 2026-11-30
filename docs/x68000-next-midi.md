# X68000 on the ZX Spectrum Next KS3: MIDI

The X68000's MIDI board (Sharp CZ-6BM1, a Yamaha YM3802 at EAFA00, interrupt level 4 with its own vector) can be
switched on, for MIDI **out** on the Next's expansion edge connector. It is **off** by default: `midi=on` in `core.cfg`
or the disk menu's OPTIONS page turns it on (software looks for the board when it starts, so reset or restart the game
after changing it). Games that support the MIDI board drive an external
MT-32, SC-55 or other module (or, later, an mt32-pi) through a small adapter card.

## 1. The controller (`next/rtl/x68k_midi.sv`)

A SystemVerilog port of [midiori](https://github.com/tdaede/midiori) v2's gateware (`gateware/midiori.py`, CC0): a
reduced YM3802 that midiori's author has tested with the games in its `docs/GAMES.md` (Street Fighter II, Final Fight,
Akumajou Dracula, Detana!! TwinBee, Garou Densetsu, ...). The module is named `em3802`, with upstream em3802's
generics and ports, and replaces `rtl/sound/midiif/em3802.vhd` in the build (`prepare.py --replace`), so `X68K_top`
binds it unchanged.

- Implemented: the 16-byte transmit FIFO, break, transmitter idle and active sensing (0xFE after 80 ms idle), the
  interrupt controller (ISR / IER / ICR, vector from IVR's offset and the lowest pending source), the general timer
  (ISR 7), the MIDI clock timer and click counter (ISR 1), FIFO-Tx empty (ISR 6), the IC reset, and the constant reads
  midiori returns for the receive and status registers. 31,250 bps 8N1.
- Not implemented (as midiori): MIDI IN and THRU, the receive FIFOs, SYNC and CLICK outputs, the sequencer, GPIO.
- One change from midiori: after an active-sensing byte, its FIFO handshake could send the next byte twice; here the
  transmitter takes either the 0xFE or the FIFO's head.
- Size: 226 LUTs on its own (upstream's full em3802: 1,389, mostly its own logic and its MIDI receiver).
- Verified: `next/sim/midi/run_midi.ps1` (19 checks: midiori's register test, the serial bytes decoded, FIFO full,
  interrupts and vectors, the general timer's period, break, active sensing).
- Off, the board is absent (`pMidi_en` = 0, from the disk controller's OPTIONS register): EAFA00 gives a bus error,
  as on a machine without one.

## 2. The edge connector

The board's expansion buffers (schematic sheet 8, the same on Issue 4 and 5) are 74LVX4245 level shifters from the
FPGA's 3.3 V to 5 V, with 100 R in series and 10k pull-ups, and 74LV4T125 one-way buffers. Their direction comes from
the FPGA: BUSACK turns the address and control buffers (high: FPGA -> bus; low: bus -> FPGA), Y the data buffers.

Whatever is in the slot may be a Spectrum peripheral, so the connector is only ever in a state the Next core itself
uses (`x68k_next_top.sv`, from `zxnext_top_issue5.vhd`):

| | MIDI off (default) | MIDI on |
|---|---|---|
| Address, MREQ, IORQ, RD, WR, M1 | not driven (buffers bus -> FPGA, BUSACK low): the Next core with its expansion bus disabled | driven idle: MREQ / IORQ / RD / WR / M1 inactive, A0-A14 high, **A15 = MIDI out** |
| Data | not driven (Y low) | not driven (Y low) |
| HALT, RFSH, CLK, +3 disk lines | high | high |
| INT, RESET | released (open drain, pulled up) | released |

With MIDI on the bus is as a Z80's between bus cycles: no peripheral decodes anything without MREQ or IORQ, so A15's
changes reach none. Switching on, BUSACK goes high first and the FPGA drives its side of the buffers 1.6 us later;
switching off, the FPGA lets go first and BUSACK goes low 1.6 us later, so the FPGA and the buffers never drive the
same wire. (Before this, releases 1-6 left these pins to the FPGA's weak pull-downs: BUSACK low kept the address and
control lines undriven, as now, and INT / RESET have strong pull-ups on the board, but HALT, RFSH and the +3 disk lines
were probably held low.)

On the Spectrum edge connector (schematic sheet 6) A15 is pin 1A, the end pin on the side with D7 and D0; +5 V is
pin 3B and ground pins 6B-7B on the other side (the side with A14 and A12). Check against your prototyping card's
numbering before wiring: the key slot is between pins 4 and 6.

## 3. Adapter: MIDI OUT (5 V)

The standard 5 V MIDI OUT circuit, on a Spectrum edge-connector prototyping card:

```
  +5 V ----[220 R]---- DIN pin 4
  A15  ----[220 R]---- DIN pin 5
  GND  --------------- DIN pin 2 (shield)
```

(DIN pins 1 and 3 unconnected.) The board's own 100 R adds to the pin-5 resistor; the loop current stays near 6 mA,
inside the MIDI specification's range.

## 4. Open points

- MIDI IN (music software that reads a keyboard): needs the YM3802's receiver, which midiori leaves out, and an
  opto-isolated input (a 6N138) on a bus -> CPU line such as WAIT.
- The setting isn't saved: `midi=on` in `core.cfg` makes it the default.
- An mt32-pi on the accelerator header (Pi Zero 2 W): the same serial output on GPIO 15, and the Pi's I2S audio mixed
  into the core's sound.
