// X68000 for the Next: HDMI packets around the scan converter's picture. Made from NX32's sn_hdmi.sv (Core
// v0.25.0; see next/rtl/from_nx32) with two changes:
//   - Audio Clock Regeneration N and CTS are inputs: the pixel clock is the X68000's dot clock (38.87, 50.33 or
//     69.55 MHz, from the 50 MHz oscillator), so each family has its own exact pair for 48 kHz (x68k_next_top).
//   - The AVI InfoFrame says VIC 0 (not a CEA-861 mode), RGB, 4:3 picture (active format: as the picture), default
//     (full) range.
// hs and vs must be active low (the top normalises them): the data island starts at the falling edge of hs and
// needs 86 clocks before the display enable (the X68000's sync and back porch are far longer).
//
// sn_hdmi's description follows.
// HDMI (spec section 7): the TMDS symbols of the picture plus audio. The DVI stream from sn_tmds gets the HDMI
// periods added in the blanking: video preambles and guard bands before each active line, and on every line a data
// island of two packets (HDMI 1.4, section 5.2.3): packet 0 carries the audio samples waiting (up to 4 stereo,
// L-PCM 16-bit in IEC 60958 sub-frames), packet 1 the AVI InfoFrame (line 1), the audio InfoFrame (line 2), Audio
// Clock Regeneration (every 16th line, N 6144 and CTS 27000: 48 kHz exactly against the 27 MHz pixel clock, both from
// the one oscillator) or a null packet.
//
// The input stream is delayed by 16 clocks so the video preamble can be placed ahead of each line from the undelayed DE.
// The island sits at the start of horizontal sync: 8 clocks of preamble, 2 of guard band, 2 x 32 of packets, 2 of guard
// band, well clear of the video preamble 46 clocks later (720 x 480p: 62 clocks of sync, 60 of back porch).
module x68k_hdmi (
  input  logic        clk,                // the pixel clock (the scan clock)
  input  logic        de, hs, vs,         // hs and vs active low
  input  logic [7:0]  r, g, b,
  // audio, from the 40 MHz domain: a new 48 kHz sample each time a_tog changes, held in between (833 clocks)
  input  logic        a_tog,
  input  logic [15:0] a_l, a_r,
  input  logic [19:0] acr_n, acr_cts,    // Audio Clock Regeneration (quasi-static: change only with the clock)
  input  logic        hdmi_mode,         // 1: HDMI (data islands); 0: plain DVI, for a DVI display (from another clock domain)
  output logic [9:0]  sym [3]
);
  localparam int D = 16;

  // ---------------------------------------------------------------- the delayed picture, DVI-encoded
  logic [D:1] de_h, hs_h, vs_h;
  logic [23:0] rgb_h [1:D];
  always_ff @(posedge clk) begin
    de_h <= {de_h[D-1:1], de};
    hs_h <= {hs_h[D-1:1], hs};
    vs_h <= {vs_h[D-1:1], vs};
    rgb_h[1] <= {r, g, b};
    for (int i = 2; i <= D; i++) rgb_h[i] <= rgb_h[i-1];
  end
  wire de_o = de_h[D], hs_o = hs_h[D], vs_o = vs_h[D];
  logic [9:0] dvi [3];
  sn_tmds u_tmds_b (.clk, .de(de_o), .d(rgb_h[D][7:0]),   .c({vs_o, hs_o}), .q(dvi[0]));
  sn_tmds u_tmds_g (.clk, .de(de_o), .d(rgb_h[D][15:8]),  .c(2'b00),        .q(dvi[1]));
  sn_tmds u_tmds_r (.clk, .de(de_o), .d(rgb_h[D][23:16]), .c(2'b00),        .q(dvi[2]));

  // ---------------------------------------------------------------- position in the line
  logic       hs_p, vs_p;
  logic [7:0] p;                      // clocks since the start of horizontal sync (stops at 255)
  logic [9:0] line;                   // lines since the start of vertical sync
  always_ff @(posedge clk) begin
    hs_p <= hs_o;
    vs_p <= vs_o;
    if (hs_p && !hs_o) begin p <= '0; line <= line + 1'b1; end
    else if (p != 8'd255) p <= p + 1'b1;
    if (vs_p && !vs_o) line <= '0;
  end

  // ---------------------------------------------------------------- audio samples: clock crossing and a 4-deep FIFO
  logic [2:0]  tog_s;
  logic [31:0] fifo [4];
  logic [1:0]  f_wr, f_rd;
  logic [2:0]  f_n;
  logic        take;                  // the island takes the samples waiting
  logic [2:0]  taken;
  always_ff @(posedge clk) begin
    tog_s <= {tog_s[1:0], a_tog};
    if (tog_s[2] != tog_s[1] && f_n != 3'd4) begin
      fifo[f_wr] <= {a_r, a_l};       // held for over a microsecond: safe to sample now
      f_wr <= f_wr + 1'b1;
    end
    if (take) f_rd <= f_rd + 2'(taken);
    f_n <= f_n + ((tog_s[2] != tog_s[1] && f_n != 3'd4) ? 3'd1 : 3'd0) - (take ? taken : 3'd0);
  end

  // ---------------------------------------------------------------- packets
  // IEC 60958 channel status: only the sampling frequency is given (bits 24-27: 48 kHz is 0100, bit 25 set)
  logic [7:0]  frame;                 // the IEC frame number, 0..191
  logic [23:0] hdr;
  logic [55:0] sp [4];
  logic        loading;               // p == 9 or 41: load the next packet

  function automatic logic [55:0] subframe_pair(input logic [31:0] s, input logic [7:0] fr);
    logic c;
    c = (fr == 8'd25);
    return {^{s[31:16], c}, c, 1'b0, 1'b0,      // right: P C U V
            ^{s[15:0], c},  c, 1'b0, 1'b0,      // left
            s[31:16], 8'd0, s[15:0], 8'd0};     // 24-bit samples, the 16 bits at the top
  endfunction

  always_ff @(posedge clk) begin
    take <= 1'b0;
    if (p == 8'd9) begin
      // packet 0: audio samples, or a null packet
      logic [2:0] n;
      logic [3:0] present, bflag;
      logic [7:0] fr;
      n = (f_n > 3'd4) ? 3'd4 : f_n;
      present = '0; bflag = '0; fr = frame;
      for (int i = 0; i < 4; i++) begin
        sp[i] <= '0;
        if (3'(i) < n) begin
          present[i] = 1'b1;
          bflag[i] = (fr == 8'd0);
          sp[i] <= subframe_pair(fifo[f_rd + 2'(i)], fr);
          fr = (fr == 8'd191) ? 8'd0 : fr + 1'b1;
        end
      end
      frame <= fr;
      taken <= n; take <= (n != 0);
      hdr <= (n != 0) ? {bflag, 4'b0000, 4'b0000, present, 8'h02} : 24'h0;
    end else if (p == 8'd41) begin
      // packet 1
      for (int i = 0; i < 4; i++) sp[i] <= '0;
      if (line == 10'd1) begin                                    // AVI InfoFrame: RGB, 4:3, VIC 0
        // PB1 10: RGB, active format present (A0); PB2 18: picture 4:3 (M = 01), active format as picture (R = 1000);
        // PB3-PB5 0: no IT content flags, default range, VIC 0, no repetition.
        // Checksum 0x100 - (0x82 + 0x02 + 0x0D + 0x10 + 0x18) = 0x47.
        hdr <= 24'h0D_02_82;
        sp[0] <= {8'h00, 8'h00, 8'h00, 8'h18, 8'h10, 8'h47};      // PB5..PB0
      end else if (line == 10'd2) begin                           // audio InfoFrame: 2 channels, refer to stream
        hdr <= 24'h0A_01_84;
        sp[0] <= {8'h00, 8'h00, 8'h00, 8'h00, 8'h01, 8'h70};      // PB5..PB0 (checksum 0x70)
      end else if (line[3:0] == 4'd4) begin                       // Audio Clock Regeneration: SB0..SB6 = 0, CTS, N
        hdr <= 24'h00_00_01;
        for (int i = 0; i < 4; i++)
          sp[i] <= {acr_n[7:0], acr_n[15:8], 4'h0, acr_n[19:16], acr_cts[7:0], acr_cts[15:8], 4'h0, acr_cts[19:16], 8'h00};
      end else hdr <= 24'h0;                                      // null
    end
  end

  // ---------------------------------------------------------------- serialising with BCH ECC (G(x) = 1 + x^6 + x^7 + x^8)
  function automatic logic [7:0] ecc1(input logic [7:0] e, input logic bit_in);
    return (e >> 1) ^ ((e[0] ^ bit_in) ? 8'b1000_0011 : 8'd0);
  endfunction

  wire        in_pkt = (p >= 8'd10) && (p < 8'd74);
  wire [4:0]  k = in_pkt ? 5'(p - 8'd10) : 5'd0;                  // clock within the packet
  logic [7:0] ecc_h, ecc_s [4];
  logic       hbit;
  logic [3:0] sb0, sb1;
  always_comb begin
    hbit = (k < 5'd24) ? hdr[k] : ecc_h[k - 5'd24];
    for (int i = 0; i < 4; i++) begin
      sb0[i] = (k < 5'd28) ? sp[i][{k, 1'b0}] : ecc_s[i][{k[1:0], 1'b0}];
      sb1[i] = (k < 5'd28) ? sp[i][{k, 1'b1}] : ecc_s[i][{k[1:0], 1'b1}];
    end
  end
  always_ff @(posedge clk) begin
    if (p == 8'd9 || p == 8'd41) begin ecc_h <= '0; for (int i = 0; i < 4; i++) ecc_s[i] <= '0; end
    else if (in_pkt) begin
      if (k < 5'd24) ecc_h <= ecc1(ecc_h, hdr[k]);
      if (k < 5'd28) for (int i = 0; i < 4; i++) ecc_s[i] <= ecc1(ecc1(ecc_s[i], sp[i][{k, 1'b0}]), sp[i][{k, 1'b1}]);
    end
  end

  // ---------------------------------------------------------------- TERC4 and the period selection
  function automatic logic [9:0] terc4(input logic [3:0] d);
    unique case (d)
      4'h0: return 10'b1010011100; 4'h1: return 10'b1001100011; 4'h2: return 10'b1011100100; 4'h3: return 10'b1011100010;
      4'h4: return 10'b0101110001; 4'h5: return 10'b0100011110; 4'h6: return 10'b0110001110; 4'h7: return 10'b0100111100;
      4'h8: return 10'b1011001100; 4'h9: return 10'b0100111001; 4'hA: return 10'b0110011100; 4'hB: return 10'b1011000110;
      4'hC: return 10'b1010001110; 4'hD: return 10'b1001110001; 4'hE: return 10'b0101100011; default: return 10'b1011000011;
    endcase
  endfunction
  localparam logic [9:0] CTL01 = 10'b0010101011;   // control symbol for {C1, C0} = 01
  localparam logic [9:0] CTL00 = 10'b1101010100;
  localparam logic [9:0] GB_VIDEO_02 = 10'b1011001100, GB_1 = 10'b0100110011;

  logic       ovr;                    // override the DVI symbol (registered, aligned with sn_tmds)
  logic [9:0] isl [3];
  always_ff @(posedge clk) begin
    ovr <= 1'b1;
    isl[0] <= dvi[0];                 // (unused when ovr is low)
    if (de_o) ovr <= 1'b0;
    else if (de_h[D-1] || de_h[D-2]) begin                                     // video guard band
      isl[0] <= GB_VIDEO_02; isl[1] <= GB_1; isl[2] <= GB_VIDEO_02;
    end else if (|de_h[D-3:D-10]) begin                                        // video preamble: CTL 1000
      isl[1] <= CTL01; isl[2] <= CTL00;
    end else if (p < 8'd8) begin                                               // data island preamble: CTL 1010
      isl[1] <= CTL01; isl[2] <= CTL01;
    end else if (p == 8'd8 || p == 8'd9 || p == 8'd74 || p == 8'd75) begin    // data island guard band
      isl[0] <= terc4({2'b11, vs_o, hs_o}); isl[1] <= GB_1; isl[2] <= GB_1;
    end else if (in_pkt) begin
      isl[0] <= terc4({k != 5'd0, hbit, vs_o, hs_o});
      isl[1] <= terc4(sb0);
      isl[2] <= terc4(sb1);
    end else ovr <= 1'b0;
  end
  // In the preambles channel 0 keeps its sync control symbol from sn_tmds.
  logic ch0_dvi;
  always_ff @(posedge clk) ch0_dvi <= !de_o && !(de_h[D-1] || de_h[D-2]) && ((|de_h[D-3:D-10]) || p < 8'd8);
  // DVI mode: the DVI stream as it is, nothing in the blanking but control symbols.
  logic [1:0] mode_s;
  always_ff @(posedge clk) mode_s <= {mode_s[0], hdmi_mode};
  wire hdmi_on = mode_s[1];
  assign sym[0] = (hdmi_on && ovr && !ch0_dvi) ? isl[0] : dvi[0];
  assign sym[1] = (hdmi_on && ovr) ? isl[1] : dvi[1];
  assign sym[2] = (hdmi_on && ovr) ? isl[2] : dvi[2];
endmodule
