// X68000 for the Next: the scan converter, so a plain VGA monitor (31 kHz only) can show every X68000 mode, with
// line buffers only (no frame buffer: the SRAM is full). In the scan clock domain, between the core's video output
// and the VGA DAC (and later HDMI).
//
//   31 kHz modes: passed through unchanged (no delay).
//   15 kHz modes: each line shown twice ("x2"): 31 kHz-class output.
//   24 kHz modes: every 3 input lines become 4 output lines ("x4/3"): of a group of 3 input lines s, s+1, s+2 (being
//                 received), the output shows s-1, s-1, s, s+1 at 4/3 the line rate: 32 kHz-class output.
//   native = 1: always passed through (CRT / external scaler users).
// Output lines are locked to the input lines, so the frame rate is the X68000's own. The mode is chosen by the line
// period, measured against the 40 MHz clock (31 kHz: ~1,270 clocks; 24 kHz: ~1,620; 15 kHz: ~2,540).
//
// Each input line's pixels (at the core's pixel enable, while the display is enabled) go into one of four line
// buffers (1,024 x 18 bits: 6 bits per colour); its period, sync width and display start are measured in scan clocks,
// and so is the pixel period. Within an output line a position in input scan clocks advances by 2 (x2) or by 1, 1, 2
// in turn (x4/3) per scan clock, which places the sync pulse, the display window and each pixel exactly as in the
// input line, compressed. No division: the pixel index is a counter.
module x68k_scanconv (
  input  logic       clk,             // the scan clock (the core's dot clock)
  input  logic       clk_ref,         // 40 MHz, to measure the line period
  input  logic       native,          // 1: no conversion
  // the core's video (pVideo*): each pixel held between pixel enables
  input  logic       in_pce,          // pixel enable (pVideoClk)
  input  logic       in_hs, in_vs, in_de,
  input  logic [7:0] in_r, in_g, in_b,
  // to the DAC (one scan clock later than the input in pass-through)
  output logic       out_hs, out_vs, out_de,
  output logic [7:0] out_r, out_g, out_b,
  output logic [1:0] mode,            // 0 pass, 1 x2, 2 x4/3
  output logic       hs_pol, vs_pol   // the input's (and output's) sync polarity: the active level
);
  // ============================================================================================ mode (40 MHz)
  logic [2:0]  hs_r;
  logic [12:0] per_cnt = '0;
  logic [1:0]  mode_ref = 2'd0;
  always_ff @(posedge clk_ref) begin
    hs_r <= {hs_r[1:0], in_hs};
    per_cnt <= (per_cnt != 13'h1FFF) ? per_cnt + 13'd1 : per_cnt;
    if (hs_r[2] && !hs_r[1]) begin                       // a falling edge each line, whatever the polarity
      per_cnt <= '0;
      mode_ref <= (per_cnt > 13'd2080) ? 2'd1 : (per_cnt > 13'd1440) ? 2'd2 : 2'd0;
    end
  end
  logic [1:0] mode_s1 = '0, mode_s2 = '0;
  always_ff @(posedge clk) begin mode_s1 <= mode_ref; mode_s2 <= mode_s1; end
  wire [1:0] cmode = native ? 2'd0 : mode_s2;
  assign mode = cmode;

  // ============================================================================================ input side
  logic        hs_act = 1'b0, vs_act = 1'b0;   // sync polarity: the level held for less time
  assign hs_pol = hs_act, vs_pol = vs_act;
  logic [12:0] hs_hi = '0, hs_lo = '0;
  logic [10:0] vl_hi = '0, vl_lo = '0;         // lines started with vsync high / low, this frame count
  logic        hs_q = 1'b0;
  logic [12:0] lin_cnt = '0, lin = 13'd2000, hsw = 13'd100, de_start = 13'd200;
  logic [3:0]  npc = 4'd2, pc_cnt = '0;       // scan clocks per pixel
  logic [10:0] wpix = '0, npix = 11'd512;      // pixel being written; pixels in the last line
  logic [1:0]  wbuf = '0;                      // buffer being written
  logic [3:0]  buf_vs = '0, buf_de = '0;       // per buffer: vsync at the line's start; display seen in the line
  logic        line_start = 1'b0;
  logic        de_q = 1'b0;
  always_ff @(posedge clk) begin
    hs_q <= in_hs; de_q <= in_de;
    line_start <= 1'b0;
    if (in_hs) hs_hi <= hs_hi + 13'd1; else hs_lo <= hs_lo + 13'd1;
    lin_cnt <= (lin_cnt != 13'h1FFF) ? lin_cnt + 13'd1 : lin_cnt;
    if (in_hs == hs_act && hs_q != hs_act) begin          // a line starts with its sync
      lin <= lin_cnt; lin_cnt <= 13'd1;
      hs_act <= (hs_hi < hs_lo); hs_hi <= '0; hs_lo <= '0;
      if (wpix != 0) npix <= wpix;
      wbuf <= wbuf + 2'd1; wpix <= '0;
      buf_vs[wbuf + 2'd1] <= (in_vs == vs_act);
      buf_de[wbuf + 2'd1] <= 1'b0;
      if (in_vs) vl_hi <= vl_hi + 11'd1; else vl_lo <= vl_lo + 11'd1;
      if (vl_hi + vl_lo == 11'd1023) begin vs_act <= (vl_hi < vl_lo); vl_hi <= '0; vl_lo <= '0; end
      line_start <= 1'b1;
    end
    if (hs_q == hs_act && in_hs != hs_act) hsw <= lin_cnt;   // the sync ends
    if (in_de && !de_q) de_start <= lin_cnt;
    // clocks per pixel: between two pixel enables of a line (not across the blanking, where the count saturates)
    if (in_pce) begin if (pc_cnt >= 4'd2 && pc_cnt != 4'hF) npc <= pc_cnt; pc_cnt <= 4'd1; end
    else if (pc_cnt != 4'hF) pc_cnt <= pc_cnt + 4'd1;
    if (in_pce && in_de && wpix != 11'd1024) begin wpix <= wpix + 11'd1; buf_de[wbuf] <= 1'b1; end
  end

  // ---- line buffers: 4 x 1,024 x 18 bits
  logic [17:0] lb [4096];
  logic [17:0] lb_q;
  logic [11:0] raddr;
  always_ff @(posedge clk) begin
    if (in_pce && in_de && wpix != 11'd1024) lb[{wbuf, wpix[9:0]}] <= {in_r[7:2], in_g[7:2], in_b[7:2]};
    lb_q <= lb[raddr];
  end

  // ============================================================================================ output side
  // Output lines start at fixed points of an input line (x2: 0, L/2) or of a group of 3 (x4/3: 0, 3L/4, 3L/2, 9L/4).
  logic [1:0]  grp = '0;                // x4/3: input line within the group
  logic [14:0] t = '0;                  // scan clocks since the input line (x2) / group (x4/3) started
  logic [14:0] at1 = '0, at2 = '0, at3 = '0;   // output line starts 1-3 (in t)
  logic [1:0]  gbase = '0;             // x4/3: the buffer of the group's first line
  logic [2:0]  oline = '0;             // output lines started in this line / group
  logic [1:0]  obuf = '0;
  logic [12:0] ic = '0;                // position in the output line, in input scan clocks
  logic [1:0]  ph = '0;                // x4/3: 1, 1, 2 rotation
  logic [3:0]  pp = '0;                // input clocks into the current pixel
  logic [10:0] rpix = '0;              // pixel shown
  logic        o_go;                    // start an output line this clock
  wire  [14:0] l15 = {2'b00, lin};
  wire  [14:0] l3  = (l15 << 1) + l15;  // 3 x lin
  always_comb begin
    o_go = 1'b0;
    if (cmode == 2'd1) o_go = (line_start) || (oline == 3'd1 && t == at1);
    else               o_go = (line_start && grp == 2'd2) || (oline == 3'd1 && t == at1) ||
                             (oline == 3'd2 && t == at2) || (oline == 3'd3 && t == at3);
  end
  wire [1:0] step = (cmode == 2'd1) ? 2'd2 : (ph == 2'd2) ? 2'd2 : 2'd1;
  always_ff @(posedge clk) begin
    t <= t + 15'd1;
    if (line_start) begin
      grp <= (grp == 2'd2 || cmode == 2'd1) ? 2'd0 : grp + 2'd1;
      if (cmode == 2'd1) begin t <= 15'd1; oline <= '0; at1 <= l15 >> 1; end
      else if (grp == 2'd2) begin
        t <= 15'd1; oline <= '0; gbase <= wbuf;      // (line_start comes a clock after wbuf moved on)
        at1 <= l3 >> 2; at2 <= l3 >> 1; at3 <= (l3 >> 1) + (l3 >> 2);
      end
    end
    if (o_go) begin
      oline <= (line_start) ? 3'd1 : oline + 3'd1;
      ic <= '0; ph <= '0; pp <= '0; rpix <= '0;
      if (cmode == 2'd1) obuf <= line_start ? wbuf - 2'd1 : obuf;   // the line just completed
      else case (line_start ? 3'd0 : oline)
        3'd0, 3'd1: obuf <= line_start ? wbuf - 2'd1 : gbase - 2'd1;   // line s-1
        3'd2:       obuf <= gbase;                              // line s
        default:    obuf <= gbase + 2'd1;                       // line s+1
      endcase
    end else begin
      ic <= ic + 13'(step);
      ph <= (ph == 2'd2) ? 2'd0 : ph + 2'd1;
      if (ic >= de_start) begin
        if ({1'b0, pp} + {3'd0, step} >= {1'b0, npc}) begin pp <= pp + 4'(step) - npc; rpix <= rpix + 11'd1; end
        else pp <= pp + 4'(step);
      end
    end
  end
  assign raddr = {obuf, rpix[9:0]};
  wire c_hs = ic < hsw;
  wire c_de = buf_de[obuf] && ic >= de_start && rpix < npix;

  // ============================================================================================ out
  logic c_hs_d, c_de_d, c_vs_d;
  always_ff @(posedge clk) begin
    c_hs_d <= c_hs; c_de_d <= c_de; c_vs_d <= buf_vs[obuf];
    if (cmode == 2'd0) begin
      out_hs <= in_hs; out_vs <= in_vs; out_de <= in_de; {out_r, out_g, out_b} <= {in_r, in_g, in_b};
    end else begin
      out_hs <= c_hs_d ? hs_act : !hs_act;
      out_vs <= c_vs_d ? vs_act : !vs_act;
      out_de <= c_de_d;
      out_r  <= c_de_d ? {lb_q[17:12], lb_q[17:16]} : 8'd0;
      out_g  <= c_de_d ? {lb_q[11:6],  lb_q[11:10]} : 8'd0;
      out_b  <= c_de_d ? {lb_q[5:0],   lb_q[5:4]}   : 8'd0;
    end
  end
endmodule
