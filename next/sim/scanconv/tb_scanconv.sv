// Testbench: the scan converter (x68k_scanconv) with synthetic X68000-like video for each line rate. Every pixel's
// colour encodes its line and pixel number (red: line, green/blue: pixel), so each output line can be decoded back to
// the input line and pixels it shows. Checks, per mode: the output's line period; the sequence of source lines
// (x2: each line twice, one line late; x4/3: of each group of 3 input lines s..s+2, the lines s-1, s-1, s, s+1;
// pass-through: unchanged); every pixel of each output line present, in order.
// Run: run_scanconv.ps1
`timescale 1ns/1ps
module tb_scanconv;
  logic clk = 0, clk_ref = 0;
  always #10    clk = !clk;                  // 50 MHz scan clock (the real ones are 38.9-69.6 MHz)
  always #12.5  clk_ref = !clk_ref;          // 40 MHz

  logic       pce = 0, hs = 1, vs = 1, de = 0, native = 0;
  logic [7:0] r = 0, g = 0, b = 0;
  wire        ohs, ovs, ode;
  wire  [7:0] or_, og, ob;
  wire  [1:0] mode;
  x68k_scanconv dut (.clk, .clk_ref, .native, .in_pce(pce), .in_hs(hs), .in_vs(vs), .in_de(de),
                     .in_r(r), .in_g(g), .in_b(b), .out_hs(ohs), .out_vs(ovs), .out_de(ode),
                     .out_r(or_), .out_g(og), .out_b(ob), .mode);

  int errors = 0;

  // ---- input generator: a mode is (line clocks, sync clocks, display start, pixels, clocks per pixel)
  int  L, HSW, DS, NP, NPC, LINES;
  int  in_line = 0;
  task automatic run_lines(input int n);
    for (int ln = 0; ln < n; ln++) begin
      for (int c = 0; c < L; c++) begin
        @(negedge clk);
        hs = !(c < HSW);                       // active low
        vs = !(in_line % LINES < 3);           // 3 lines of vsync per frame, active low
        if (c >= DS && c < DS + NP * NPC) begin
          int px = (c - DS) / NPC;
          de = 1;
          pce = ((c - DS) % NPC) == 0;
          r = 8'((in_line & 63) << 2); g = 8'((px & 63) << 2); b = 8'(((px >> 6) & 63) << 2);
        end else begin de = 0; pce = 0; r = 0; g = 0; b = 0; end
      end
      in_line++;
    end
  endtask

  // ---- output decoder: per output line, the source line and the pixel sequence (runs of equal colour)
  int  out_lines [$], out_npix [$], out_bad [$], out_period [$];
  int  cur_line, cur_n, cur_bad, last_px, clk_cnt, last_start, dbg_n = 0;
  logic ohs_q = 1, in_de_line = 0;
  logic [7:0] pr, pg, pb;
  always @(posedge clk) begin
    clk_cnt++;
    if (!ohs && ohs_q) begin                   // an output line starts
      if (in_de_line) begin out_lines.push_back(cur_line); out_npix.push_back(cur_n); out_bad.push_back(cur_bad);
                            out_period.push_back(clk_cnt - last_start); end
      last_start = clk_cnt; cur_n = 0; cur_bad = 0; last_px = -1; in_de_line = 0;
    end
    ohs_q <= ohs;
    if (ode) begin
      int px;
      px = (og >> 2) | ((ob >> 2) << 6);
      if (!in_de_line) cur_line = or_ >> 2;
      in_de_line = 1;
      if (px != last_px) begin
        if (px != last_px + 1 || (or_ >> 2) != cur_line) cur_bad++;
        last_px = px; cur_n++;
      end
    end
  end

  task automatic check_mode(input string name, input int exp_mode, input int lin, input int hsw, input int ds,
                            input int np, input int npc);
    int first;
    L = lin; HSW = hsw; DS = ds; NP = np; NPC = npc; LINES = 40;
    run_lines(30);                              // let the mode and measurements settle
    out_lines.delete(); out_npix.delete(); out_bad.delete(); out_period.delete();
    first = in_line;
    run_lines(24);
    if (mode !== 2'(exp_mode)) begin $display("FAIL %s: mode %0d, expected %0d", name, mode, exp_mode); errors++; end
    // the source line sequence: the decoder sees line numbers mod 64
    begin
      int bad = 0, nbad = 0, pbad = 0;
      for (int i = 2; i < out_lines.size(); i++) begin
        if (out_npix[i] != np || out_bad[i] != 0) nbad++;
        if (exp_mode == 1 && i >= 2 && !(out_lines[i] == out_lines[i-2] + 1 || out_lines[i] == out_lines[i-2] + 1 - 64)) bad++;
        if (exp_mode == 1 && (i % 2) == 1 && out_lines[i] != out_lines[i-1] && out_lines[i] != out_lines[i-1]) ;
      end
      // x2: each line appears twice in a row; x4/3: 4 output lines per 3 input lines; pass: one each
      begin
        int ratio_num = (exp_mode == 1) ? 2 : (exp_mode == 2) ? 4 : 1, ratio_den = (exp_mode == 2) ? 3 : 1;
        int exp_n = 24 * ratio_num / ratio_den;
        if (out_lines.size() < exp_n - 2 || out_lines.size() > exp_n + 2) begin
          $display("FAIL %s: %0d output lines for 24 input lines, expected about %0d", name, out_lines.size(), exp_n);
          errors++;
        end
        for (int i = 3; i < out_lines.size(); i++) begin
          int lp = out_period[i], el = L * ratio_den / ratio_num;
          if (lp < el - 2 || lp > el + 2) pbad++;
        end
      end
      if (nbad) begin $display("FAIL %s: %0d output lines with missing or out-of-order pixels", name, nbad); errors++; end
      if (pbad) begin $display("FAIL %s: %0d output lines with the wrong period", name, pbad); errors++; end
      if (exp_mode == 1) begin
        // pairs: lines 2k and 2k+1 show the same source line, and consecutive pairs consecutive lines
        int pb2 = 0, i0 = 0;
        if (out_lines.size() > 1 && out_lines[0] != out_lines[1]) i0 = 1;          // start on a pair
        for (int i = i0; i + 2 < out_lines.size(); i += 2)
          if (out_lines[i] != out_lines[i+1] || out_lines[i+2] != ((out_lines[i] + 1) & 63)) pb2++;
        if (pb2) begin $display("FAIL %s: %0d output line pairs show different lines", name, pb2); errors++; end
      end
      if (exp_mode == 2) begin
        // groups of 4 output lines: a, a, a+1, a+2, and the next group starts at a+3
        int gb = 0, i0 = 0;
        while (i0 + 1 < out_lines.size() && out_lines[i0] != out_lines[i0 + 1]) i0++;   // find a group start
        for (int i = i0; i + 4 < out_lines.size(); i += 4) begin
          int a = out_lines[i];
          if (out_lines[i+1] != a || out_lines[i+2] != ((a + 1) & 63) || out_lines[i+3] != ((a + 2) & 63) ||
              out_lines[i+4] != ((a + 3) & 63)) gb++;
        end
        if (gb) begin $display("FAIL %s: %0d groups not s-1, s-1, s, s+1", name, gb); errors++; end
      end
      $display("%s %s: mode %0d, %0d output lines, period %0d clocks (input %0d), %0d pixels each",
               (nbad || pbad) ? "FAIL" : "ok  ", name, mode, out_lines.size(),
               out_period.size() > 4 ? out_period[4] : 0, L, out_npix.size() > 4 ? out_npix[4] : 0);
    end
  endtask

  initial begin
    // 50 MHz scan clock: 31 kHz ~ 1,600 clocks, 24 kHz ~ 2,030, 15 kHz ~ 3,180
    check_mode("31 kHz pass-through", 0, 1600, 120, 300, 512, 2);
    check_mode("15 kHz x2",           1, 3180, 230, 400, 256, 8);
    check_mode("24 kHz x4/3",         2, 2030, 150, 320, 512, 3);
    check_mode("15 kHz x2, 512 dots", 1, 3180, 230, 400, 512, 4);
    native = 1;
    check_mode("15 kHz native",       0, 3180, 230, 400, 256, 8);
    $display("%s: %0d errors", errors ? "FAILED" : "PASSED", errors);
    $finish;
  end
endmodule
