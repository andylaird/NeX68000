# X68000 on the ZX Spectrum Next KS3: video output

The main display is a **VGA monitor that accepts only 31 kHz-class modes** (the usual PC monitor); HDMI is occasional.
The X68000 itself sends 15, 24 and 31 kHz modes at its own frame rates (about 55-62 Hz), and the Next has no memory
for a frame buffer (the SRAM is full), so conversion uses line buffers only.

## 1. Native timing (the core)

`x68k_native_crtc` generates the X68000's timing from the mode's dot clock: 38.864 MHz (15 kHz modes, family 1),
69.552 MHz (31 kHz modes, family 0) or 50.350 MHz (768-dot modes on later models, family 2), divided by 2-8 per pixel.
The board top (`x68k_next_top.sv`) makes the three clocks (two MMCMs), picks the one the requested mode needs and
passes it through `u_mmcm_scan` as `scanclk` (and a 56.25-degree copy for the VGA DAC's data), as MiSTer's
reconfigurable PLL does. The IPL's text screen is mode 6: 768 x 512, 31 kHz, 69.55 MHz / 2 per pixel.

## 2. The scan converter (`next/rtl/x68k_scanconv.sv`)

| Input | Output | How |
|---|---|---|
| 31 kHz | unchanged | passed through, no delay |
| 15 kHz | x2 lines (31 kHz class) | each line shown twice, one line late |
| 24 kHz | x4/3 lines (32 kHz class) | of each 3 input lines s..s+2, show s-1, s-1, s, s+1 |
| any, `native = 1` | unchanged | for CRTs and external scalers |

- The mode is chosen from the line period measured against 40 MHz, not from the CRTC registers.
- Four line buffers of 1,024 x 18 bits (6 bits per colour), written at the core's pixel enable while the display is
  enabled.
- Output lines are locked to the input lines (the frame rate stays the X68000's). Within an output line a position in
  input scan clocks advances by 2 (x2) or 1, 1, 2 (x4/3) per scan clock, so sync, display window and pixels keep their
  places, compressed; the pixel index is a counter (no division).
- Size: 266 LUTs, 293 FFs, 2 block RAM tiles; 69.55 MHz met with 9.9 ns slack (synthesis, XC7A35T).
- Verified (`next/sim/scanconv/run_scanconv.ps1`): all three conversions and native, line periods, source-line order
  and every pixel of every output line.

## 3. HDMI

HDMI carries the converter's output, the same picture as VGA (with the disk menu): 31 kHz-class lines at the X68000's
own frame rate (~55 Hz for 31 kHz modes, ~61 Hz for 15 kHz). Most PC monitors accept that; a TV insisting on exactly
50/60 Hz won't, and without a frame buffer that can't be fixed.

- **Pixel clock:** the scan clock itself (38.87, 50.33 or 69.55 MHz), so each X68000 dot is repeated 2-8 times (768
  dots are 1,536 clocks wide); the display sees the X68000's own timing. `u_mmcm_scan` runs its VCO at 20 x the dot
  clock (777-1,391 MHz) to give 5 x scanclk as well; OSERDESE2 pairs (10:1, DDR) serialise, clocked from global buffers
  because the four pairs are in three I/O banks. A mode change relocks the MMCM, so the display resynchronises.
- **Packets (`next/rtl/x68k_hdmi.sv`, from NX32's `sn_hdmi`):** syncs made active low (the converter reports the
  polarity); a data island at the start of each horizontal sync; AVI InfoFrame VIC 0 (not a CEA mode), RGB full range, 4:3;
  48 kHz stereo (the core's samples taken every 833.33 clocks at 40 MHz), with Audio Clock Regeneration values exact for
  each dot clock: 69.55 MHz N 5,632 / CTS 63,750; 38.87 MHz N 4,940 / CTS 31,250; 50.33 MHz N 19,456 / CTS 159,375.
- **HDMI or DVI:** a DVI monitor shows HDMI's data islands (the audio and InfoFrames) as noise, so they can be
  turned off: `hdmi=dvi` in `core.cfg` gives plain DVI (picture only), `hdmi=hdmi` HDMI with sound; without either
  line the Next's own HDMISound setting decides (CONFIG.INI `hdmisound`, which the KS3 firmware passes in its config
  block at +6). The KS3 firmware ignores the line; the disk controller's firmware reads it (`video_setup`) and sets
  `hdmi_audio` (register VIDEO, 8058). The display's EDID can't be read: on the board the DDC level shifters (schematic
  sheet 7, Q9 / Q10) aren't fitted, and the I2C bus reaches only the HDMI redriver (NX32's EDID detection has the
  same limit).
- `DEBUG_STRIP` builds show the debug screen on HDMI instead.
