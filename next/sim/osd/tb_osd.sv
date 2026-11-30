// Testbench: x68k_osd on a synthetic display (lines of 1000 scan clocks, 768 with display enable from clock 100;
// frames of 525 lines, 480 with display enable from line 30). The box is then at x 128 (in the display-enabled part),
// line 112. Characters: row 0 col 0 'A', col 1 inverse 'A', col 2 'B'; the font gives 'A' a diagonal (row r: bit
// 7 - r % 8) and 'B' a full first row. Every pixel of the second frame is checked against the expected colour.
// Run: run_osd.ps1
`timescale 1ns/1ps
module tb_osd;
  logic clk = 1'b0, wclk = 1'b0;
  always #7.2 clk = !clk;                     // ~69.5 MHz scan clock
  always #12.5 wclk = !wclk;                  // 40 MHz
  logic        we = 1'b0, on = 1'b0;
  logic [10:0] waddr;
  logic [7:0]  wdata;
  logic        hs = 1'b0, vs = 1'b0, de = 1'b0;
  logic [7:0]  r = 8'd1, g = 8'd2, b = 8'd3;
  wire         o_hs, o_vs, o_de;
  wire  [7:0]  o_r, o_g, o_b;

  x68k_osd dut (.clk, .wclk, .we, .waddr, .wdata, .on_async(on), .hs, .vs, .de, .r, .g, .b,
                .o_hs, .o_vs, .o_de, .o_r, .o_g, .o_b);

  task automatic wr(input int a, input logic [7:0] d);
    @(posedge wclk); we <= 1'b1; waddr <= 11'(a); wdata <= d;
    @(posedge wclk); we <= 1'b0;
  endtask
  function automatic logic [7:0] font(input int code, input int row);
    if (code == 8'h41) return 8'h80 >> (row % 8);
    if (code == 8'h42) return row == 0 ? 8'hFF : 8'h00;
    return 8'h00;
  endfunction
  logic [7:0] chars [512];

  // the video: x, y of the current input clock
  int xc = 0, yc = 0, frame = 0;
  always @(posedge clk) begin
    xc <= (xc == 999) ? 0 : xc + 1;
    if (xc == 999) begin
      yc <= (yc == 524) ? 0 : yc + 1;
      if (yc == 524) frame <= frame + 1;
    end
  end
  always_comb begin
    hs = xc < 50;
    vs = yc < 3;
    de = xc >= 100 && xc < 868 && yc >= 30 && yc < 510;
  end

  // expected output for the previous clock's input pixel
  int errors = 0, checks = 0, ink = 0, inv_px = 0;
  int xd, yd;
  logic ded;
  always @(posedge clk) begin
    xd <= xc - 100; yd <= yc - 30; ded <= de;
    if (frame == 2 && ded) begin
      logic [7:0] er, eg, eb;
      int bx, by;
      bx = xd - 128; by = yd - 112;
      if (bx >= 0 && bx < 512 && by >= 0 && by < 256) begin
        int col, row, code, px, inv, bit_;
        col = bx / 16; row = by / 16; px = (bx % 16) / 2;
        code = chars[row * 32 + col];
        inv = code[7];
        code = code & 8'h7F;
        bit_ = (font(code, by % 16) >> (7 - px)) & 1;
        if (bit_) begin er = inv ? 16 : 240; eg = inv ? 32 : 240; eb = inv ? 96 : 240; ink++; end
        else      begin er = inv ? 200 : 16; eg = inv ? 220 : 32; eb = inv ? 255 : 96; end
        if (inv) inv_px++;
      end else begin er = 1; eg = 2; eb = 3; end
      checks++;
      if ({o_r, o_g, o_b} !== {er, eg, eb}) begin
        if (errors < 10) $display("FAIL x %0d y %0d: %0d %0d %0d, expected %0d %0d %0d", xd, yd, o_r, o_g, o_b, er, eg, eb);
        errors++;
      end
    end
  end

  initial begin
    for (int i = 0; i < 512; i++) chars[i] = 8'h20;
    chars[0] = 8'h41; chars[1] = 8'hC1; chars[2] = 8'h42;
    for (int i = 0; i < 512; i++) wr(i, chars[i]);
    for (int c = 8'h20; c < 8'h80; c++) for (int row = 0; row < 16; row++) wr(11'h200 + (c - 8'h20) * 16 + row, font(c, row));
    on = 1'b1;
    wait (frame == 3);
    if (errors == 0 && ink > 0 && inv_px > 0)
      $display("PASSED: %0d pixels checked (%0d ink, %0d inverse)", checks, ink, inv_px);
    else $display("FAILED: %0d of %0d pixels wrong (%0d ink, %0d inverse)", errors, checks, ink, inv_px);
    $finish;
  end
endmodule
