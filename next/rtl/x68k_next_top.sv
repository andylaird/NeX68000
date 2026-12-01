// X68000 for the ZX Spectrum Next KS3 (Issue 5 board, XC7A35T): the board top level around the core (X68K_top, the
// Next variant made by next/tools/make_top.py, with the SRAM memory system).
//
// Stage 2: clocks, resets, the core's clock enables, SRAM, VGA (31 kHz modes native, 15 and 24 kHz modes through the
// scan converter, x68k_scanconv), PS/2 keyboard and mouse, two joysticks, audio, and disk images from the SD card
// (x68k_disk), the Next's own keyboard (x68k_nextkbd) and Mega Drive pads in MiSTer's pad modes (x68k_joy).
// HDMI: the same picture as VGA (after the scan converter and the menu) with 48 kHz audio, at the scan clock; or the
// debug screen with DEBUG_STRIP. No real-time clock (sysrtc 0: the board's RTC has no battery fitted).
//
// Clocks (50 MHz oscillator):
//   u_mmcm_sys    VCO 1,200 MHz: 80 MHz memory/video clock (ramclk = vidclk), 40 MHz system clock (sysclk, fdcclk,
//                 sndclk), and the 38.864 MHz dot clock (/30.875, +71 ppm). 80 and 40 have aligned edges.
//   u_mmcm_vid    VCO 956.25 MHz: the 69.552 MHz (/13.75, -92 ppm) and 50.350 MHz (/19, -418 ppm) dot clocks.
//   dot clock     the clock the current video mode needs (as MiSTer's reconfigurable PLL: x68k_video_clock.sv's
//                 families 0-2; its 60 Hz "boost" family is not offered): a BUFGMUX_CTRL picks 69.55 or 50.35 MHz
//                 for u_mmcm_scan's CLKIN1, 38.86 MHz is its CLKIN2, and CLKINSEL chooses (a BUFG-BUFG cascade
//                 can't be placed).
//   u_mmcm_scan   x20 VCO (777-1,391 MHz over the three inputs): scanclk, the core's native timing clock, the same
//                 clock 56.25 degrees later for the VGA DAC's data, and 5 x scanclk for the HDMI serialisers (10 bits
//                 per pixel, DDR). It is reset and relocked on every switch.
// The video-clock controller (sysclk) follows the core's requested mode (pVideoMode) as x68k_video_clock does:
// scan_ready drops, the mux switches if the dot clock changes, the scan MMCM relocks and settles, then active_mode
// (scan_mode) takes the new mode and scan_ready returns.
module x68k_next_top #(
  parameter string FW_HEX = "",      // the disk controller's firmware ($readmemh image, next/fw/build.sh)
  parameter string FW_HEX_HI = "",   // its upper 4 KB
  parameter int POR_BITS  = 16,      // power-on reset: 2^POR_BITS system clocks (1.6 ms); shorter in simulation
  parameter bit DEBUG_STRIP = 1'b0   // 1: the diagnostic strip over the top left of the picture (see below)
) (
  input  logic        clock_50_i,
  input  logic        btn_reset_n_i,
  input  logic        btn_divmmc_n_i,
  input  logic        btn_multiface_n_i,

  output wire  [20:0] ram_addr_o,
  inout  wire  [15:0] ram_data_io,
  output wire         ram_cs_n_o,
  output wire         ram_oe_n_o,
  output wire         ram_we_n_o,
  output wire         ram_ub_n_o,
  output wire         ram_lb_n_o,

  inout  wire  [27:0] accel_io,
  output logic        audioext_l_o,
  output logic        audioext_r_o,
  output logic        audioint_o,
  inout  wire         i2c_scl_io,
  inout  wire         i2c_sda_io,
  output logic        esp_tx_o,
  input  logic        esp_rx_i,
  output logic        esp_cts_n_o,
  input  logic        esp_rtr_n_i,
  inout  wire         esp_gpio0_io,
  inout  wire         esp_gpio2_io,
  output wire  [7:0]  keyb_row_o,
  input  logic [6:0]  keyb_col_i,
  inout  wire         ps2_clk_io,
  inout  wire         ps2_data_io,
  inout  wire         ps2_pin6_io,
  inout  wire         ps2_pin2_io,
  input  logic        joyp1_i, joyp2_i, joyp3_i, joyp4_i, joyp6_i, joyp9_i,
  output logic        joyp7_o,
  output logic        joysel_o,
  output logic        sd_cs0_n_o,
  output logic        sd_cs1_n_o,
  output logic        sd_sclk_o,
  output logic        sd_mosi_o,
  input  logic        sd_miso_i,
  // the expansion edge connector (buffered to 5 V: schematic sheet 8): as the Next core with its expansion bus
  // disabled, or (MIDI on) held idle with MIDI out on A15; and the +3 disk lines (held inactive)
  output wire  [15:0] bus_addr_o,
  output wire         bus_iorq_n_o, bus_mreq_n_o, bus_wr_n_o, bus_m1_n_o, bus_int_n_o,
  output logic        bus_busack_n_o, bus_y_o, bus_rfsh_n_o, bus_halt_n_o, bus_clk35_o,
  output logic        bus_p3_mtr_n_o, bus_p3_drd_n_o, bus_p3_dwr_n_o,
  inout  wire         bus_rd_n_io, bus_rst_n_io,
  output logic [3:0]  hdmi_p_o,
  output logic [3:0]  hdmi_n_o,
  output logic [3:0]  rgb_r_o,
  output logic [3:0]  rgb_g_o,
  output logic [3:0]  rgb_b_o,
  output logic        hsync_o,
  output logic        vsync_o,
  output logic        vgaclk_o,
  output logic        vgaclkn_o
);
  // ================================================================================================ clocks
  // the oscillator through a global buffer: several MMCMs in different clock regions take it (as the SRAM test core)
  wire clk50_i, clk50;
  IBUFG u_ibuf50 (.I(clock_50_i), .O(clk50_i));
  BUFG  u_bufg50 (.I(clk50_i), .O(clk50));

  wire sys_fb, sys_fb_b, clk80_u, clk40_u, dot38_u, sys_locked;
  MMCME2_BASE #(
    .CLKIN1_PERIOD   (20.0),
    .DIVCLK_DIVIDE   (1),
    .CLKFBOUT_MULT_F (24.0),        // VCO 1,200 MHz
    .CLKOUT0_DIVIDE_F(30.875),      // 38.8664 MHz (X68000 38.863632 MHz, +71 ppm)
    .CLKOUT1_DIVIDE  (15),          // 80 MHz
    .CLKOUT2_DIVIDE  (30)           // 40 MHz
  ) u_mmcm_sys (
    .CLKIN1(clk50), .CLKFBIN(sys_fb_b), .CLKFBOUT(sys_fb), .CLKFBOUTB(),
    .CLKOUT0(dot38_u), .CLKOUT0B(), .CLKOUT1(clk80_u), .CLKOUT1B(), .CLKOUT2(clk40_u), .CLKOUT2B(),
    .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
    .LOCKED(sys_locked), .PWRDWN(1'b0), .RST(1'b0));
  BUFG u_bufg_sysfb (.I(sys_fb), .O(sys_fb_b));
  wire clk80, clk40;
  BUFG u_bufg80 (.I(clk80_u), .O(clk80));
  BUFG u_bufg40 (.I(clk40_u), .O(clk40));

  wire vid_fb, vid_fb_b, dot69_u, dot50_u, vid_locked;
  MMCME2_BASE #(
    .CLKIN1_PERIOD   (20.0),
    .DIVCLK_DIVIDE   (1),
    .CLKFBOUT_MULT_F (19.125),      // VCO 956.25 MHz
    .CLKOUT0_DIVIDE_F(13.75),       // 69.5455 MHz (X68000 69.5519 MHz, -92 ppm)
    .CLKOUT1_DIVIDE  (19)           // 50.3289 MHz (X68000 50.350 MHz, -418 ppm)
  ) u_mmcm_vid (
    .CLKIN1(clk50), .CLKFBIN(vid_fb_b), .CLKFBOUT(vid_fb), .CLKFBOUTB(),
    .CLKOUT0(dot69_u), .CLKOUT0B(), .CLKOUT1(dot50_u), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
    .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
    .LOCKED(vid_locked), .PWRDWN(1'b0), .RST(1'b0));
  BUFG u_bufg_vidfb (.I(vid_fb), .O(vid_fb_b));

  // dot clock: family 0 = 69.55, 1 = 38.86, 2 = 50.35 (x68k_video_clock.sv)
  logic [1:0] dot_sel = 2'd1;
  wire dot_hi, dot38;
  BUFGMUX_CTRL u_dotmux (.I0(dot69_u), .I1(dot50_u), .S(dot_sel == 2'd2), .O(dot_hi));
  BUFG         u_bufg38 (.I(dot38_u), .O(dot38));

  logic scan_mmcm_rst = 1'b1;
  wire scan_fb, scan_fb_b, scan_u, scan_ph_u, tmds_u, scan_locked;
  MMCME2_ADV #(
    .BANDWIDTH       ("OPTIMIZED"),
    .CLKIN1_PERIOD   (14.378),      // 69.55 MHz (or 50.35, slower)
    .CLKIN2_PERIOD   (25.731),      // 38.86 MHz
    .DIVCLK_DIVIDE   (1),
    .CLKFBOUT_MULT_F (20.0),        // VCO 1,391 MHz at 69.55 (the -2 part's limit is 1,440)
    .CLKOUT0_DIVIDE_F(20.0),        // scanclk = the dot clock
    .CLKOUT1_DIVIDE  (20),
    .CLKOUT1_PHASE   (56.25),       // VGA data: 2.2-4.0 ns after scanclk (the DAC's hold time); steps of 2.25
    .CLKOUT2_DIVIDE  (4)            // HDMI bit-pair clock: 5 x scanclk (194-348 MHz)
  ) u_mmcm_scan (
    .CLKIN1(dot_hi), .CLKIN2(dot38), .CLKINSEL(dot_sel != 2'd1), .CLKFBIN(scan_fb_b), .CLKFBOUT(scan_fb), .CLKFBOUTB(),
    .CLKOUT0(scan_u), .CLKOUT0B(), .CLKOUT1(scan_ph_u), .CLKOUT1B(), .CLKOUT2(tmds_u), .CLKOUT2B(),
    .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
    .LOCKED(scan_locked), .PWRDWN(1'b0), .RST(scan_mmcm_rst),
    .DADDR(7'd0), .DCLK(1'b0), .DEN(1'b0), .DI(16'd0), .DO(), .DRDY(), .DWE(1'b0),
    .PSCLK(1'b0), .PSEN(1'b0), .PSINCDEC(1'b0), .PSDONE(),
    .CLKINSTOPPED(), .CLKFBSTOPPED());
  BUFG u_bufg_scanfb (.I(scan_fb), .O(scan_fb_b));
  wire scanclk, scanclk_ph, tmdsclk;
  BUFG u_bufg_scan   (.I(scan_u),    .O(scanclk));
  BUFG u_bufg_scanph (.I(scan_ph_u), .O(scanclk_ph));
  BUFG u_bufg_tmds   (.I(tmds_u),    .O(tmdsclk));    // a global buffer: the HDMI pairs are in three banks

  // ================================================================================================ resets
  // power-on and the reset button; the core also waits for its own memory and disk initialisation
  logic rst_btn_held;
  sn_debounce #(.CYCLES(400_000)) u_db_rst (.clk(clk40), .rst(!sys_locked), .btn_n(btn_reset_n_i),
                                            .held(rst_btn_held), .pressed());
  logic nmi_btn_held;
  sn_debounce #(.CYCLES(400_000)) u_db_nmi (.clk(clk40), .rst(!sys_locked), .btn_n(btn_multiface_n_i),
                                            .held(nmi_btn_held), .pressed());
  logic drv_btn_held;                                 // the DRIVE button: the disk menu
  sn_debounce #(.CYCLES(400_000)) u_db_drv (.clk(clk40), .rst(!sys_locked), .btn_n(btn_divmmc_n_i),
                                            .held(drv_btn_held), .pressed());
  logic [POR_BITS-1:0] por_cnt = '0;
  logic        core_rstn = 1'b0;
  always_ff @(posedge clk40) begin
    if (!sys_locked || rst_btn_held) begin por_cnt <= '0; core_rstn <= 1'b0; end
    else if (!(&por_cnt)) por_cnt <= por_cnt + 1'b1;
    else core_rstn <= 1'b1;
  end
  wire plllock = sys_locked && vid_locked;

  // ================================================================================================ clock enables
  // as MiSTer's X68000.sv: sys_ce 10 MHz, CPU phases, sound and OPM enables. Turbo (the disk controller's OPTIONS,
  // from core.cfg or the disk menu) runs the 68000 at 20 MHz instead of 10; everything else keeps its rate. It
  // switches only on a 10 MHz boundary, as on MiSTer.
  logic       sys_ce = 1'b0, mpu_cep = 1'b0, mpu_cen = 1'b0, snd_ce = 1'b0;
  logic       cpu_turbo, turbo_q = 1'b0;
  logic [1:0] opm_ce = '0;
  logic [1:0] div_sys = '0;
  logic [3:0] div_snd = '0, div_snd2 = '0;
  logic [4:0] div_opm = '0;
  wire        snd_clockmode;
  always_ff @(posedge clk40) begin
    div_sys  <= div_sys + 2'd1;
    div_snd  <= (div_snd  == 4'd4)  ? 4'd0 : div_snd + 4'd1;
    div_snd2 <= (div_snd2 == 4'd9)  ? 4'd0 : div_snd2 + 4'd1;
    div_opm  <= (div_opm  == 5'd19) ? 5'd0 : div_opm + 5'd1;
    opm_ce[0] <= div_snd2 == 4'd9;
    opm_ce[1] <= div_opm == 5'd19;
    sys_ce   <= &div_sys;
    if (&div_sys) turbo_q <= cpu_turbo;
    mpu_cep  <= turbo_q ?  div_sys[0] : ( div_sys[1] & div_sys[0]);
    mpu_cen  <= turbo_q ? !div_sys[0] : (!div_sys[1] & div_sys[0]);
    snd_ce   <= snd_clockmode ? (div_snd2 == 4'd9) : (div_snd == 4'd4);
  end

  // ================================================================================================ video clock control
  wire [3:0] req_mode;                              // the core's requested mode (pVideoMode)
  logic [3:0] req_s1, req_s2, cand, active_mode = '0;
  logic [5:0] quiet = '0;
  logic       scan_ready = 1'b0, applied_valid = 1'b0;
  logic [2:0] vc_state = '0;
  logic [11:0] vc_cnt = '0;
  logic       lock_s1 = 1'b0, lock_s2 = 1'b0;
  localparam logic [2:0] VC_IDLE = 3'd0, VC_RESET = 3'd1, VC_LOCK = 3'd2, VC_SETTLE = 3'd3;
  function automatic logic [1:0] family(input logic [3:0] m);
    if (m[1:0] == 2'd3) return 2'd2;      // 50.35 MHz
    else if (!m[2])     return 2'd1;      // 38.86 MHz
    else                return 2'd0;      // 69.55 MHz
  endfunction
  always_ff @(posedge clk40) begin
    req_s1 <= req_mode; req_s2 <= req_s1;
    lock_s1 <= scan_locked; lock_s2 <= lock_s1;
    if (req_s2 != cand) begin cand <= req_s2; quiet <= '0; end
    else if (!(&quiet)) quiet <= quiet + 6'd1;
    if (!plllock) begin
      vc_state <= VC_IDLE; scan_ready <= 1'b0; applied_valid <= 1'b0; scan_mmcm_rst <= 1'b1;
    end else case (vc_state)
      VC_IDLE: begin
        if (applied_valid && !lock_s2) begin scan_ready <= 1'b0; applied_valid <= 1'b0; end
        if ((&quiet) && cand == req_s2 && (!applied_valid || cand != active_mode)) begin
          scan_ready <= 1'b0;
          if (!applied_valid || family(cand) != dot_sel) begin
            dot_sel <= family(cand); scan_mmcm_rst <= 1'b1; vc_cnt <= '0; vc_state <= VC_RESET;
          end else begin
            vc_cnt <= '0; vc_state <= VC_SETTLE;
          end
        end
      end
      VC_RESET: begin                     // let the mux switch, then restart the scan MMCM
        vc_cnt <= vc_cnt + 12'd1;
        if (vc_cnt == 12'd255) begin scan_mmcm_rst <= 1'b0; vc_state <= VC_LOCK; end
      end
      VC_LOCK: if (lock_s2) begin vc_cnt <= '0; vc_state <= VC_SETTLE; end
      VC_SETTLE: begin
        vc_cnt <= vc_cnt + 12'd1;
        if (&vc_cnt) begin
          active_mode <= cand; applied_valid <= 1'b1; scan_ready <= 1'b1; vc_state <= VC_IDLE;
        end
      end
      default: vc_state <= VC_IDLE;
    endcase
  end

  // ================================================================================================ inputs
  // PS/2: the Next's port has two pin pairs, the main one (clock, data) and pins 6 and 2 (reached through a splitter).
  // A keyboard, a mouse, or both on a splitter either way round: before the X68000 starts (power-up and every reset)
  // x68k_ps2probe resets whatever is on each pair and tells a keyboard (AA) from a mouse (AA then its ID, 00) from
  // nothing; then the core's keyboard converter gets the pair with the keyboard and its mouse converter the pair with
  // the mouse. Main pair: the keyboard's, unless it has the mouse, or has nothing while the other pair has a keyboard.
  // The lines are open drain: the core's 'out' signals are 1 to release a line, 0 to pull it low.
  wire       kb_clk_out, kb_dat_out, ms_clk_out, ms_dat_out;
  wire       pm_clk_low, pm_dat_low, pa_clk_low, pa_dat_low, pm_done, pa_done;
  wire [1:0] pm_kind, pa_kind;                         // 0 nothing, 1 keyboard, 2 mouse
  x68k_ps2probe #(.CLK_KHZ(40_000)) u_probe_main (.clk(clk40), .run(core_rstn), .clk_in(ps2_clk_io), .dat_in(ps2_data_io),
    .clk_low(pm_clk_low), .dat_low(pm_dat_low), .done(pm_done), .kind(pm_kind));
  x68k_ps2probe #(.CLK_KHZ(40_000)) u_probe_aux (.clk(clk40), .run(core_rstn), .clk_in(ps2_pin6_io), .dat_in(ps2_pin2_io),
    .clk_low(pa_clk_low), .dat_low(pa_dat_low), .done(pa_done), .kind(pa_kind));
  wire ps2_ready = pm_done && pa_done;
  logic ps2_swap = 1'b0;                               // main pair -> mouse converter, pins 6 / 2 -> keyboard converter
  always_ff @(posedge clk40)
    if (ps2_ready) ps2_swap <= (pm_kind == 2'd2) || (pm_kind == 2'd0 && pa_kind == 2'd1);
  wire kb_clk_in = ps2_swap ? ps2_pin6_io : ps2_clk_io;
  wire kb_dat_in = ps2_swap ? ps2_pin2_io : ps2_data_io;
  wire ms_clk_in = ps2_swap ? ps2_clk_io  : ps2_pin6_io;
  wire ms_dat_in = ps2_swap ? ps2_data_io : ps2_pin2_io;
  wire main_clk_low = !ps2_ready ? pm_clk_low : !(ps2_swap ? ms_clk_out : kb_clk_out);
  wire main_dat_low = !ps2_ready ? pm_dat_low : !(ps2_swap ? ms_dat_out : kb_dat_out);
  wire aux_clk_low  = !ps2_ready ? pa_clk_low : !(ps2_swap ? kb_clk_out : ms_clk_out);
  wire aux_dat_low  = !ps2_ready ? pa_dat_low : !(ps2_swap ? kb_dat_out : ms_dat_out);
  assign ps2_clk_io  = main_clk_low ? 1'b0 : 1'bz;
  assign ps2_data_io = main_dat_low ? 1'b0 : 1'bz;
  assign ps2_pin6_io = aux_clk_low  ? 1'b0 : 1'bz;
  assign ps2_pin2_io = aux_dat_low  ? 1'b0 : 1'bz;

  // joysticks: the Next's two ports, read as Mega Drive / Atari pads (sn_pads); the X68000 port takes
  // {B, A, right, left, down, up}, active low, as MiSTer's default 2-button mapping
  logic [15:0] joy0, joy1;
  logic        pads_sel, pads_p7;
  sn_pads #(.STEP(183)) u_pads (.clk(clk40), .rst(!sys_locked),
    .p1_n(joyp1_i), .p2_n(joyp2_i), .p3_n(joyp3_i), .p4_n(joyp4_i), .p6_n(joyp6_i), .p9_n(joyp9_i),
    .p7(pads_p7), .sel(pads_sel), .joy0(joy0), .joy1(joy1));
  assign joyp7_o  = pads_p7;
  assign joysel_o = pads_sel;
  // the disk menu (x68k_disk's firmware, drawn by x68k_osd): while it is open, keys and pads go to it
  wire        osd_on, osd_we, menu_kbd, menu_kev;
  wire [10:0] osd_addr;
  wire [7:0]  osd_wdata;
  wire [5:0]  menu_key;
  wire        sram_ld, sram_st;              // the battery SRAM's load / save (below)
  logic       sram_wr = 1'b0;

  // each port as the pad type chosen on the keyboard (EXTEND + SYMBOL + 1-4 / 5-8; x68k_joy), through the
  // X68000's port select lines; idle while the disk menu is open
  wire [5:0] pjoy_a, pjoy_b;
  wire       joysel_a, joysel_b;
  wire [1:0] joy_mode0, joy_mode1;
  x68k_joy u_joy_a (.clk(clk40), .mode(joy_mode0), .str(joysel_a), .pad(osd_on ? 16'd0 : joy0), .pj(pjoy_a));
  x68k_joy u_joy_b (.clk(clk40), .mode(joy_mode1), .str(joysel_b), .pad(osd_on ? 16'd0 : joy1), .pj(pjoy_b));

  // the Next's own keyboard, as X68000 key codes into the core's keyboard converter (x68k_nextkbd)
  wire [7:0] key_row_n;
  wire       xkb_req, xkb_ack;
  wire [7:0] xkb_code;
  wire [3:0] xkb_rep, xkb_int;
  wire [7:0] kbd_last;
  x68k_nextkbd u_kbd (.clk(clk40), .rst(!sys_locked), .key_row_n(key_row_n), .key_col_n(keyb_col_i),
    .xkb_req, .xkb_code, .xkb_ack, .xkb_rep, .xkb_int, .joy_mode0, .joy_mode1, .kp_mode(), .dbg_last(kbd_last),
    .menu_active(osd_on), .menu_kbd, .menu_kev, .menu_key);
  for (genvar r = 0; r < 8; r++) begin : g_keyrow
    assign keyb_row_o[r] = key_row_n[r] ? 1'bz : 1'b0;   // one row pulled low at a time, the others floating
  end

  // ================================================================================================ disks
  // The disk controller (x68k_disk, docs/x68000-next-disks.md): FemtoRV32 + firmware. It finds the images chosen in
  // the KS3 firmware's picker on SD card 0, mounts them in the core's MiSTer disk slots and serves their sectors; it
  // reads the firmware's names and config block through the memory system's auxiliary port. The 68000 stays in reset
  // until it has mounted them (disk_release).
  wire  [7:0]  d_mounted, d_readonly, d_ack, d_bdout, d_rd, d_wr, d_bdin;
  wire  [63:0] d_imgsize;
  wire  [8:0]  d_baddr;
  wire         d_bwr;
  wire  [31:0] d_lba;
  wire  [20:0] aux_addr;
  wire  [15:0] aux_wdat, aux_rdat;
  wire         aux_req, aux_we, aux_ack, disk_release;
  wire  [7:0]  disk_code, disk_retries;
  logic hdmi_audio, midi_en;                          // HDMI with audio or plain DVI; the MIDI board (OPTIONS)
  x68k_disk #(.FW_HEX(FW_HEX), .FW_HEX_HI(FW_HEX_HI), .CLK_MHZ(40)) u_disk (
    .clk(clk40), .rst(!sys_locked),       // not the reset button: the disks stay mounted across an X68000 reset
    .sd_cs_n(sd_cs0_n_o), .sd_sclk(sd_sclk_o), .sd_mosi(sd_mosi_o), .sd_miso(sd_miso_i),
    .aux_addr, .aux_wdat, .aux_req, .aux_we, .aux_rdat, .aux_ack,
    .mist_mounted(d_mounted), .mist_readonly(d_readonly), .mist_imgsize(d_imgsize),
    .mist_lba(d_lba), .mist_rd(d_rd), .mist_wr(d_wr), .mist_ack(d_ack),
    .mist_buffaddr(d_baddr), .mist_buffdout(d_bdout), .mist_buffwr(d_bwr), .mist_buffdin(d_bdin),
    .core_release(disk_release), .dbg_code(disk_code), .dbg_retries(disk_retries),
    .osd_we, .osd_addr, .osd_wdata, .osd_on, .menu_btn(drv_btn_held), .menu_kbd, .menu_kev, .menu_key,
    .joy({joy1, joy0}), .sram_ld, .sram_st, .sram_wr, .hdmi_audio, .midi_en, .turbo(cpu_turbo));

  // ================================================================================================ the core
  wire [7:0]  v_r, v_g, v_b;
  wire        v_hs, v_vs, v_en, v_pce;
  wire [15:0] snd_l, snd_r;
  wire        midi_tx;                              // the MIDI board's serial output (expansion connector A15)
  wire [7:0]  dbg_flags;
  wire [23:0] dbg_addr;
  wire        dbg_as_n, dbg_rw_n, dbg_pix_nz, scan_rstn_core;
  // the battery SRAM (ED0000-ED3FFF): its image on the card is loaded at start-up and saved after the 68000 writes it
  logic sram_as_q = 1'b1;
  always_ff @(posedge clk40) begin
    sram_as_q <= dbg_as_n;
    sram_wr   <= sram_as_q && !dbg_as_n && !dbg_rw_n && dbg_addr[23:14] == 10'h3B4;
  end
  wire [15:0] dbg_mem;
  wire [7:0]  dbg_io;
  wire [15:0] dbg_gfx;
  X68K_top u_core (
    .ramclk(clk80), .sysclk(clk40), .vidclk(clk80),
    .scanclk(scanclk), .scan_ready(scan_ready), .scan_mode(active_mode), .scan_reset_out(scan_rstn_core),
    .fdcclk(clk40), .sndclk(clk40),
    .ram_ce(1'b1), .sys_ce(sys_ce), .mpu_cep(mpu_cep), .mpu_cen(mpu_cen), .fd_ce(1'b1), .snd_ce(snd_ce),
    .opm_ce(opm_ce), .cm_out(snd_clockmode), .vid_hz(1'b0), .plllock(plllock), .CPUS(1'b0),
    .sysrtc(65'd0),
    .ram_addr_o, .ram_data_io, .ram_cs_n_o, .ram_oe_n_o, .ram_we_n_o, .ram_ub_n_o, .ram_lb_n_o,
    // ROMs are preloaded into SRAM by the KS3 firmware (core.cfg), so MiSTer's loader is idle and "done"
    .ldr_addr(20'd0), .ldr_aen(1'b0), .ldr_wdat(8'd0), .ldr_wr(1'b0), .ldr_ack(), .ldr_done(1'b1),
    .pPs2Clkin(kb_clk_in), .pPs2Clkout(kb_clk_out), .pPs2Datin(kb_dat_in), .pPs2Datout(kb_dat_out),
    .pPmsClkin(ms_clk_in), .pPmsClkout(ms_clk_out), .pPmsDatin(ms_dat_in), .pPmsDatout(ms_dat_out),
    .pJoyA(pjoy_a), .pJoyB(pjoy_b), .pStrA(), .pStrB(), .pJoySelA(joysel_a), .pJoySelB(joysel_b),
    .pFDSYNC(2'b00), .pFDEJECT(2'b00), .pFDMOTOR(), .pFDACTIVE(), .pFDEJECTED(), .pfdwait(2'b00),
    // disk images: the disk controller above
    .mist_mounted(d_mounted), .mist_readonly(d_readonly), .mist_imgsize(d_imgsize),
    .mist_lba(d_lba), .mist_rd(d_rd), .mist_wr(d_wr), .mist_ack(d_ack),
    .mist_buffaddr(d_baddr), .mist_buffdout(d_bdout), .mist_buffdin(d_bdin), .mist_buffwr(d_bwr),
    .pDip(4'b0000), .pLed(), .pPsw({!nmi_btn_held, 1'b1}), .pkbdtype(3'd0), .pSramld(sram_ld), .pSramst(sram_st),
    .pMidi_in(1'b1), .pMidi_out(midi_tx), .pMidi_en(midi_en),
    .pVideoClk(v_pce), .pVideoR(v_r), .pVideoG(v_g), .pVideoB(v_b), .pVideoHB(), .pVideoVB(), .pVideoEN(v_en),
    .pVideoHS(v_hs), .pVideoVS(v_vs), .pVideoF1(), .pVideo31k(), .pPixCe(1'b0), .pPixExt(1'b0),
    .pVideoMode(req_mode), .pVideoDyn(),
    .pSndL(snd_l), .pSndR(snd_r), .pSndYML(), .pSndYMR(), .pSndPCML(), .pSndPCMR(),
    .dbg_flags(dbg_flags), .dbg_addr(dbg_addr), .dbg_as_n(dbg_as_n), .dbg_rw_n(dbg_rw_n), .dbg_pix_nz(dbg_pix_nz),
    .dbg_mem(dbg_mem), .dbg_io(dbg_io), .dbg_gfx(dbg_gfx),
    .aux_addr, .aux_wdat, .aux_req, .aux_we, .aux_rdat, .aux_ack,
    // the Next keyboard's input to the keyboard converter (next/tools/patch_kbconv.py)
    .xkb_req, .xkb_code, .xkb_ack, .xkb_rep, .xkb_int,
    .rstn(core_rstn && disk_release && ps2_ready), .vid_mode(2'b00), .dHMode(2'b00), .dVMode(1'b0), .opm_sel(1'b1), .mix_fix(1'b1),
    .native_video(1'b0), .disk_mode(1'b1), .vis_mem(4'd2),
    // an SxSI hard disk mounted: copy the SxSI driver into the battery SRAM (holding the 68000 in reset), as MiSTer's
    // "Load SXSI driver on boot" does; the IPL's SRAM boot then runs it and it boots the disk
    .sxsi_inject(d_mounted[4]));

  // ================================================================================================ audio
  // the core's pSndL/pSndR are swapped as in MiSTer's X68000.sv (pSndL -> right); signed 16-bit
  sn_dac u_dac_l (.clk(clk40), .rst(!core_rstn), .sample(snd_r), .q(audioext_l_o));
  sn_dac u_dac_r (.clk(clk40), .rst(!core_rstn), .sample(snd_l), .q(audioext_r_o));
  assign audioint_o = 1'b0;

  // ================================================================================================ scan converter
  // 15 kHz and 24 kHz modes to 31 kHz for a VGA monitor (x68k_scanconv); 31 kHz modes pass through.
  wire       sc0_hs, sc0_vs, sc0_de, sc_hs, sc_vs, sc_de;
  wire [7:0] sc0_r, sc0_g, sc0_b, sc_r, sc_g, sc_b;
  wire [1:0] sc_mode;
  wire       sc_hs_pol, sc_vs_pol;
  x68k_scanconv u_scanconv (.clk(scanclk), .clk_ref(clk40), .native(1'b0),
    .in_pce(v_pce), .in_hs(v_hs), .in_vs(v_vs), .in_de(v_en), .in_r(v_r), .in_g(v_g), .in_b(v_b),
    .out_hs(sc0_hs), .out_vs(sc0_vs), .out_de(sc0_de), .out_r(sc0_r), .out_g(sc0_g), .out_b(sc0_b), .mode(sc_mode),
    .hs_pol(sc_hs_pol), .vs_pol(sc_vs_pol));
  // the disk menu's overlay, over every mode (one scan clock later, all signals alike)
  x68k_osd u_osd (.clk(scanclk), .wclk(clk40), .we(osd_we), .waddr(osd_addr), .wdata(osd_wdata), .on_async(osd_on),
    .hs(sc0_hs), .vs(sc0_vs), .de(sc0_de), .r(sc0_r), .g(sc0_g), .b(sc0_b),
    .o_hs(sc_hs), .o_vs(sc_vs), .o_de(sc_de), .o_r(sc_r), .o_g(sc_g), .o_b(sc_b));

  // ================================================================================================ VGA
  // The core's native timing at the dot clock: the pixel is held between its pixel enables, so the DAC simply runs at
  // scanclk. Issue 5 DAC: the low nibble in the first half of each clock, the high nibble in the second, data from the
  // 60-degree-late clock (as NX32 and the SRAM test core).
  logic       hs_d, vs_d;
  logic [7:0] r_n, g_n, b_n;

  // ---- diagnostic strip (DEBUG_STRIP): drawn over the core's picture, so it shows even if that is black.
  // Lines 4-19 of the picture, 32 scan clocks per box. Boxes 0-7, green = true, red = false:
  //   0 CPU out of reset (cpu_rstn)   1 system reset released (srstn)   2 power on (pwr_rstn)
  //   3 disk emulation ready          4 CPU bus active (an AS within the last 20 ms)
  //   5 contrast above 0              6 the core's pixels not all black this frame (before contrast)
  //   7 scan side ready (scan_ready)
  // Box 8 blank; boxes 9-32: the CPU's last bus address, A23 first (white = 1, dark blue = 0), every frame.
  logic [23:0] dbg_a_hold;
  logic [19:0] as_recent;
  logic        as_q2 = 1'b1;
  always_ff @(posedge clk40) begin
    as_q2 <= dbg_as_n;
    if (as_q2 && !dbg_as_n) begin dbg_a_hold <= dbg_addr; as_recent <= 20'hFFFFF; end
    else if (as_recent != 0) as_recent <= as_recent - 20'd1;
  end
  // [3:0] cpu_rstn, srstn, pwr_rstn, disk ready (bit 0 first); [4] bus active; [5] contrast; [7] scan_ready;
  // [31:8] the address
  wire [31:0] dbg_sys = {dbg_a_hold, scan_ready, 1'b0, dbg_flags[3:0] != 4'd0, as_recent != 0,
                         dbg_flags[4], dbg_flags[5], dbg_flags[6], dbg_flags[7]};
  logic [31:0] dbg_s1, dbg_s2;                      // to the scan clock (slow signals; a torn frame doesn't matter)
  logic [12:0] st_x;
  logic [9:0]  st_line;
  logic [12:0] st_blank;
  logic        en_q, nz_acc, nz_frame;
  always_ff @(posedge scanclk) begin
    dbg_s1 <= dbg_sys; dbg_s2 <= dbg_s1;
    en_q <= sc_de;
    if (sc_de) begin st_x <= en_q ? st_x + 13'd1 : 13'd0; st_blank <= '0; nz_acc <= nz_acc | dbg_pix_nz; end
    else if (st_blank != 13'h1FFF) st_blank <= st_blank + 13'd1;
    if (sc_de && !en_q) st_line <= st_line + 10'd1;
    if (st_blank == 13'h1000) begin st_line <= '0; nz_frame <= nz_acc; nz_acc <= 1'b0; end   // vertical blank
  end
  wire [5:0]  st_box  = st_x[10:5];
  wire        st_on   = DEBUG_STRIP && sc_de && st_line >= 10'd4 && st_line < 10'd20 && st_box < 6'd33 && st_x[4:0] < 5'd28;
  wire [7:0]  st_flags = {dbg_s2[7], nz_frame, dbg_s2[5], dbg_s2[4], dbg_s2[3:0]};   // box 7 ... box 0
  logic [23:0] st_rgb;
  always_comb begin
    st_rgb = 24'h000000;
    if (st_box < 6'd8) st_rgb = st_flags[st_box[2:0]] ? 24'h00E000 : 24'hE00000;
    else if (st_box >= 6'd9) st_rgb = dbg_s2[8 + 23 - (st_box - 6'd9)] ? 24'hFFFFFF : 24'h000060;
  end
  always_ff @(posedge scanclk) begin hs_d <= sc_hs; vs_d <= sc_vs; end
  always_ff @(negedge scanclk) begin
    r_n <= st_on ? st_rgb[23:16] : sc_de ? sc_r : 8'd0;
    g_n <= st_on ? st_rgb[15:8]  : sc_de ? sc_g : 8'd0;
    b_n <= st_on ? st_rgb[7:0]   : sc_de ? sc_b : 8'd0;
  end
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_oddr_vgaclk (
    .Q(vgaclk_o),  .C(scanclk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_oddr_vgaclkn (
    .Q(vgaclkn_o), .C(scanclk), .CE(1'b1), .D1(1'b0), .D2(1'b1), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_oddr_hs (
    .Q(hsync_o), .C(scanclk), .CE(1'b1), .D1(hs_d), .D2(hs_d), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_oddr_vs (
    .Q(vsync_o), .C(scanclk), .CE(1'b1), .D1(vs_d), .D2(vs_d), .R(1'b0), .S(1'b0));
  generate
    for (genvar i = 0; i < 4; i++) begin : g_rgb
      ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_r (
        .Q(rgb_r_o[i]), .C(scanclk_ph), .CE(1'b1), .D1(r_n[i]), .D2(r_n[i+4]), .R(1'b0), .S(1'b0));
      ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_g (
        .Q(rgb_g_o[i]), .C(scanclk_ph), .CE(1'b1), .D1(g_n[i]), .D2(g_n[i+4]), .R(1'b0), .S(1'b0));
      ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_b (
        .Q(rgb_b_o[i]), .C(scanclk_ph), .CE(1'b1), .D1(b_n[i]), .D2(b_n[i+4]), .R(1'b0), .S(1'b0));
    end
  endgenerate

  // ================================================================================================ HDMI
  // With DEBUG_STRIP, the debug screen (x68k_debug_screen, DVI 720 x 480, its own 27 MHz clock; the pipeline is the
  // SRAM test core's). Otherwise the picture VGA gets (after the scan converter and the menu overlay) at the scan clock:
  // the X68000's own timing, 31 kHz-class lines at its frame rate (~55 Hz for 31 kHz modes, ~61 Hz for 15 kHz ones),
  // pixels repeated to the dot clock (768 dots are 1,536 clocks wide), with 48 kHz stereo (x68k_hdmi).
  // HDMI or DVI: the disk controller's firmware sets hdmi_audio from core.cfg's "hdmi=dvi" / "hdmi=hdmi", else from
  // the Next's own HDMISound setting (the KS3 firmware's config block, +6); the disk menu's OPTIONS page changes it. The display's EDID can't be read: the
  // board's DDC level shifters (schematic sheet 7, Q9 / Q10) aren't fitted; the I2C bus reaches the HDMI redriver only.
  assign i2c_scl_io = 1'bz;
  assign i2c_sda_io = 1'bz;
  generate
    if (DEBUG_STRIP) begin : g_dbg_hdmi
      wire dfb, dfb_g, d27_u, d135_u, d27, d135;
      MMCME2_BASE #(
        .CLKIN1_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(21.625),   // VCO 1,081.25 MHz
        .CLKOUT0_DIVIDE_F(40.0), .CLKOUT1_DIVIDE(8)                         // 27.03 MHz pixel, 135.2 MHz TMDS bit pair
      ) u_mmcm_dbg (
        .CLKIN1(clk50), .CLKFBIN(dfb_g), .CLKFBOUT(dfb), .CLKFBOUTB(),
        .CLKOUT0(d27_u), .CLKOUT0B(), .CLKOUT1(d135_u), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(), .PWRDWN(1'b0), .RST(1'b0));
      BUFG u_bufg_dfb (.I(dfb), .O(dfb_g));
      BUFG u_bufg_d27 (.I(d27_u), .O(d27));
      BUFG u_bufg_d135 (.I(d135_u), .O(d135));

      // CPU writes to the CRTC (E80000-E8002F) and the video controller (E82xxx): has the IPL set up the display?
      logic crtc_w = 1'b0, vc_w = 1'b0, as_q3 = 1'b1;
      always_ff @(posedge clk40) begin
        as_q3 <= dbg_as_n;
        if (as_q3 && !dbg_as_n && !dbg_rw_n) begin
          if (dbg_addr[23:6] == 18'h3A000) crtc_w <= 1'b1;
          if (dbg_addr[23:12] == 12'hE82) vc_w <= 1'b1;
        end
      end
      // disk activity, sticky: slots 0, 1, 4 mounted; FDD0 asked for a sector; an acknowledge; the SD card selected;
      // an SRAM read; then a count of the core's sector requests and the last sector number's low byte
      logic [2:0] mnt_seen = '0;
      logic       rd0_seen = 1'b0, ack_seen = 1'b0, cs_seen = 1'b0, aux_seen = 1'b0, req_q = 1'b0;
      logic [7:0] req_cnt = '0, last_lba = '0;
      always_ff @(posedge clk40) begin
        if (d_mounted[0]) mnt_seen[0] <= 1'b1;
        if (d_mounted[1]) mnt_seen[1] <= 1'b1;
        if (d_mounted[4]) mnt_seen[2] <= 1'b1;
        if (d_rd[0]) rd0_seen <= 1'b1;
        if (|d_ack) ack_seen <= 1'b1;
        if (!sd_cs0_n_o) cs_seen <= 1'b1;
        if (aux_req) aux_seen <= 1'b1;
        req_q <= |{d_rd, d_wr};
        if (|{d_rd, d_wr} && !req_q) begin req_cnt <= req_cnt + 8'd1; last_lba <= d_lba[7:0]; end
      end
      // disk data: the first byte written into the core's sector buffer for sector 0 (the boot sector: $60, a BRA),
      // and the bytes written in the last transfer / 4 (512 bytes: 1000 0000)
      logic [7:0] boot_b0 = '0, xfer_n4 = '0;
      logic [9:0] xfer_n = '0;
      logic       ack_q = 1'b0;
      always_ff @(posedge clk40) begin
        ack_q <= |d_ack;
        if (|d_ack && !ack_q) xfer_n <= '0;
        else if (d_bwr) xfer_n <= xfer_n + 10'd1;
        if (!(|d_ack) && ack_q) xfer_n4 <= xfer_n[9:2];
        if (d_bwr && d_baddr == 9'd0 && d_lba == 32'd0) boot_b0 <= d_bdout;
      end
      // graphics, sticky: the CPU wrote GVRAM; vidcont asked for GVRAM lines (g00-g03, g10-g13); a GVRAM fill ran
      logic       gvw_seen = 1'b0, gvf_seen = 1'b0;
      logic [7:0] grd_seen = '0;
      always_ff @(posedge clk40)
        if (as_q3 && !dbg_as_n && !dbg_rw_n && dbg_addr[23:21] == 3'b110) gvw_seen <= 1'b1;   // C00000-DFFFFF
      always_ff @(posedge clk80) begin
        grd_seen <= grd_seen | dbg_gfx[7:0];
        if (dbg_mem[8]) gvf_seen <= 1'b1;
      end
      logic       dde, dhs, dvs;
      logic [7:0] dr, dg, dbb;
      x68k_debug_screen u_dbg (.clk(d27),
        // row 0: CPU out of reset, system reset, power, disk ready, bus active, contrast > 0, pixels, scan side running
        .f0({scan_rstn_core, gvw_seen, dbg_flags[3:0] != 4'd0, as_recent != 0,
             dbg_flags[4], dbg_flags[5], dbg_flags[6], dbg_flags[7]}),
        .addr(dbg_a_hold),                                   // row 1: the CPU's last bus address
        // row 2: PLLs, scan MMCM locked, scan_ready, mode applied, CRTC written, VC written, board reset, scan MMCM reset
        .f2({gvf_seen, core_rstn, vc_w, crtc_w, applied_valid, scan_ready, scan_locked, plllock}),
        .b3(disk_retries),                                   // row 3: SD sector reads repeated after a CRC error
        .b4(disk_code),                                      // row 4: the disk firmware's code (x68k_disk DEBUG)
        .act({dbg_pix_nz, v_en, v_vs, v_hs}),                // row 5: HSYNC, VSYNC, display enable, pixels
        .f6({<<{boot_b0}}),                                  // row 6: the boot sector's first byte, bit 7 first
        .b7(dbg_mem),                                        // row 7: the memory system (x68k_sram_mem dbg)
        // row 8: mounted slot 0, 1, 4; FDD0 read asked; acknowledge given; SD selected; SRAM read; 68000 released
        .f8({disk_release, aux_seen, cs_seen, ack_seen, rd0_seen, mnt_seen}),
        .b9({req_cnt, last_lba}),                            // row 9: sector requests, last sector (low byte)
        // row 10: the last code the Next keyboard sent, left to right: break, then the X68000 key code (bit 6 first)
        .f10({<<{kbd_last}}),
        .de(dde), .hs(dhs), .vs(dvs), .r(dr), .g(dg), .b(dbb));
      logic [9:0] sym [3];
      sn_hdmi u_hdmi (.clk(d27), .de(dde), .hs(dhs), .vs(dvs), .r(dr), .g(dg), .b(dbb),
                      .a_tog(1'b0), .a_l(16'd0), .a_r(16'd0), .hdmi_mode(1'b0), .sym);
      logic [2:0] mod5 = '0;
      logic [9:0] sh [4];
      always_ff @(posedge d135) begin
        if (mod5 == 3'd4) begin
          mod5  <= '0;
          sh[0] <= sym[0]; sh[1] <= sym[1]; sh[2] <= sym[2];
          sh[3] <= 10'b0000011111;
        end else begin
          mod5 <= mod5 + 1'b1;
          for (int i = 0; i < 4; i++) sh[i] <= {2'b00, sh[i][9:2]};
        end
      end
      for (genvar i = 0; i < 4; i++) begin : g_ser
        logic ser;
        ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("ASYNC")) u_ser (
          .Q(ser), .C(d135), .CE(1'b1), .D1(sh[i][0]), .D2(sh[i][1]), .R(1'b0), .S(1'b0));
        OBUFDS #(.IOSTANDARD("TMDS_33")) u_obuf (.I(ser), .O(hdmi_p_o[i]), .OB(hdmi_n_o[i]));
      end
    end else begin : g_hdmi
      // audio: the core's samples (swapped as for the DAC) at exactly 48 kHz, 40 MHz / 833.33 (833, 833, 834)
      logic [9:0]  a_cnt = '0;
      logic [1:0]  a_ph = '0;
      logic        a_tog = 1'b0;
      logic [15:0] a_l, a_r;
      always_ff @(posedge clk40) begin
        if (a_cnt == ((a_ph == 2'd2) ? 10'd833 : 10'd832)) begin
          a_cnt <= '0; a_ph <= (a_ph == 2'd2) ? 2'd0 : a_ph + 2'd1;
          a_l <= snd_r; a_r <= snd_l; a_tog <= !a_tog;
        end else a_cnt <= a_cnt + 10'd1;
      end
      // Audio Clock Regeneration for 48 kHz: 128 x 48 kHz x CTS = f x N, exactly, f from the 50 MHz oscillator:
      //   69.5455 MHz (50 x 19.125 / 13.75): N 5,632, CTS 63,750
      //   38.8664 MHz (50 x 24 / 30.875):    N 4,940, CTS 31,250
      //   50.3289 MHz (50 x 19.125 / 19):    N 19,456, CTS 159,375
      // dot_sel changes only while the scan MMCM is held in reset (the controller), so it is quasi-static here.
      logic [19:0] acr_n, acr_cts;
      always_ff @(posedge clk40)
        case (dot_sel)
          2'd0:    begin acr_n <= 20'd5632;  acr_cts <= 20'd63750;  end
          2'd2:    begin acr_n <= 20'd19456; acr_cts <= 20'd159375; end
          default: begin acr_n <= 20'd4940;  acr_cts <= 20'd31250;  end
        endcase
      // the picture, syncs made active low (x68k_hdmi places its data island from the falling edge of hs)
      logic       h_de, h_hs, h_vs;
      logic [7:0] h_r, h_g, h_b;
      always_ff @(posedge scanclk) begin
        h_de <= sc_de; h_hs <= (sc_hs != sc_hs_pol); h_vs <= (sc_vs != sc_vs_pol);
        h_r <= sc_r; h_g <= sc_g; h_b <= sc_b;
      end
      logic [9:0] sym [3];
      x68k_hdmi u_hdmi (.clk(scanclk), .de(h_de), .hs(h_hs), .vs(h_vs), .r(h_r), .g(h_g), .b(h_b),
                        .a_tog, .a_l, .a_r, .acr_n, .acr_cts, .hdmi_mode(hdmi_audio), .sym);
      // serialisers: OSERDESE2 10:1 DDR (master + slave) at 5 x scanclk, LSB first; pair 3 the clock. Held in reset
      // while the scan MMCM is unlocked, released on scanclk (their CLKDIV).
      logic [3:0] ser_rst_sr = 4'hF;
      always_ff @(posedge scanclk or negedge scan_locked)
        if (!scan_locked) ser_rst_sr <= 4'hF; else ser_rst_sr <= {ser_rst_sr[2:0], 1'b0};
      logic [9:0] tw [4];
      always_ff @(posedge scanclk) begin tw[0] <= sym[0]; tw[1] <= sym[1]; tw[2] <= sym[2]; tw[3] <= 10'b0000011111; end
      for (genvar i = 0; i < 4; i++) begin : g_ser
        wire ser, sh1, sh2;
        OSERDESE2 #(.DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10), .SERDES_MODE("MASTER"),
                    .TRISTATE_WIDTH(1), .INIT_OQ(1'b0), .SRVAL_OQ(1'b0)) u_m (
          .OQ(ser), .OFB(), .TQ(), .TFB(), .SHIFTOUT1(), .SHIFTOUT2(), .TBYTEOUT(),
          .CLK(tmdsclk), .CLKDIV(scanclk), .RST(ser_rst_sr[3]), .OCE(1'b1), .TCE(1'b0), .TBYTEIN(1'b0),
          .D1(tw[i][0]), .D2(tw[i][1]), .D3(tw[i][2]), .D4(tw[i][3]), .D5(tw[i][4]), .D6(tw[i][5]), .D7(tw[i][6]),
          .D8(tw[i][7]), .SHIFTIN1(sh1), .SHIFTIN2(sh2), .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0));
        OSERDESE2 #(.DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10), .SERDES_MODE("SLAVE"),
                    .TRISTATE_WIDTH(1), .INIT_OQ(1'b0), .SRVAL_OQ(1'b0)) u_s (
          .OQ(), .OFB(), .TQ(), .TFB(), .SHIFTOUT1(sh1), .SHIFTOUT2(sh2), .TBYTEOUT(),
          .CLK(tmdsclk), .CLKDIV(scanclk), .RST(ser_rst_sr[3]), .OCE(1'b1), .TCE(1'b0), .TBYTEIN(1'b0),
          .D1(1'b0), .D2(1'b0), .D3(tw[i][8]), .D4(tw[i][9]), .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0),
          .SHIFTIN1(1'b0), .SHIFTIN2(1'b0), .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0));
        OBUFDS #(.IOSTANDARD("TMDS_33")) u_obuf (.I(ser), .O(hdmi_p_o[i]), .OB(hdmi_n_o[i]));
      end
    end
  endgenerate
  // ================================================================================================ expansion connector
  // Whatever is in the slot may be a Spectrum peripheral, so the connector is only ever in one of two states, both
  // ones the Next core itself uses:
  //   MIDI off (the default): exactly as the Next core with its expansion bus disabled (zxnext_top_issue5.vhd):
  //     BUSACK low, which turns the address and control buffers (74LVX4245, T/R from BUSACK) bus -> FPGA, so nothing
  //     is driven onto those lines (and the FPGA leaves its side undriven too); Y low, which turns the data buffers
  //     bus -> FPGA; HALT, RFSH, CLK and the +3 disk lines high; INT and RESET released (open drain, pulled up).
  //   MIDI on: BUSACK high turns the address and control buffers FPGA -> bus, and the FPGA holds the bus idle, as a
  //     Z80 between bus cycles: MREQ, IORQ, RD, WR, M1 inactive, A0-A14 high, and the MIDI board's serial output on
  //     A15 (edge pin 1A; 5 V through the board's 100 R: the standard 5 V MIDI OUT circuit, docs/x68000-next-midi.md).
  //     A peripheral decodes nothing without MREQ or IORQ, so A15's changes reach none.
  // Switching: on, BUSACK goes high first and the FPGA drives its side of the buffers only 1.6 us later; off, the
  // FPGA lets go first and BUSACK goes low 1.6 us later: the FPGA and the buffers never drive the same wire.
  logic       bus_out = 1'b0;                 // the FPGA drives the address and control lines
  logic       busack_hi = 1'b0;
  logic [5:0] bus_seq = '0;
  always_ff @(posedge clk40) begin
    if (midi_en != busack_hi || midi_en != bus_out) begin
      bus_seq <= bus_seq + 6'd1;
      if (bus_seq == 6'd63) begin
        if (midi_en) begin if (!busack_hi) busack_hi <= 1'b1; else bus_out <= 1'b1; end
        else         begin if (bus_out) bus_out <= 1'b0; else busack_hi <= 1'b0; end
      end
    end else bus_seq <= '0;
  end
  assign bus_busack_n_o = busack_hi;
  assign bus_addr_o     = bus_out ? {midi_tx, 15'h7FFF} : 16'hzzzz;
  assign {bus_iorq_n_o, bus_mreq_n_o, bus_wr_n_o, bus_m1_n_o} = bus_out ? 4'hF : 4'hz;
  assign bus_rd_n_io    = bus_out ? 1'b1 : 1'bz;
  assign bus_y_o        = 1'b0;
  assign {bus_rfsh_n_o, bus_halt_n_o, bus_clk35_o} = '1;
  assign {bus_p3_mtr_n_o, bus_p3_drd_n_o, bus_p3_dwr_n_o} = '1;
  assign bus_int_n_o    = 1'bz;               // open drain (the board's 74LVC1G07), pulled up: released
  assign bus_rst_n_io   = 1'bz;               // open drain, pulled up: released
  assign esp_tx_o     = 1'b1;
  assign esp_cts_n_o  = 1'b1;
  assign esp_gpio0_io = 1'bz;                 // the ESP boots its firmware only if these float high
  assign esp_gpio2_io = 1'bz;
  assign sd_cs1_n_o   = 1'b1;
  assign accel_io     = 'z;
endmodule
