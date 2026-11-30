// The disk menu's overlay: a 32 x 16 character box over the video, after the scan converter (so in every mode), in
// the scan clock domain. The disk controller's CPU writes the characters and the font (the X68000's own 8 x 16 font,
// copied from the CG ROM in SRAM) into a 2 KB dual-clock RAM:
//   000-1FF  characters, row x 32 + column; bit 7 = inverse video; codes below 20h show as spaces
//   200-7FF  the font: 16 bytes (rows, bit 7 = left) for each of the codes 20h-7Fh
//
// A character cell is 8 x 16 font pixels; a font pixel is 2 scan clocks wide and one output line high, so the box is
// 512 scan clocks x 256 lines. It is centred in the display area measured from the previous line (width, in scan
// clocks with display enable) and frame (lines with display enable).
//
// Characters and font rows are fetched 16 scan clocks ahead of the pixel (a character's time), one RAM read port:
// phase 0 the character, phase 2 its font row; loaded for display at the character boundary.
// Output: the video one clock later, with the box mixed in while 'on'.
module x68k_osd (
  input  logic       clk,                // scan clock
  // the RAM's write port (the disk controller's clock)
  input  logic       wclk,
  input  logic       we,
  input  logic [10:0] waddr,
  input  logic [7:0] wdata,
  input  logic       on_async,           // the overlay on (wclk domain)
  // video in / out
  input  logic       hs, vs, de,
  input  logic [7:0] r, g, b,
  output logic       o_hs = 1'b0, o_vs = 1'b0, o_de = 1'b0,
  output logic [7:0] o_r = '0, o_g = '0, o_b = '0
);
  // ---- RAM
  (* ram_style = "block" *) logic [7:0] mem [2048];
  always_ff @(posedge wclk) if (we) mem[waddr] <= wdata;
  logic [10:0] ra;
  logic [7:0]  q;
  always_ff @(posedge clk) q <= mem[ra];

  logic on_s1 = 1'b0, on = 1'b0;
  always_ff @(posedge clk) begin on_s1 <= on_async; on <= on_s1; end

  // ---- where the pixel is: x (scan clocks into the display-enabled part of the line), y (display lines)
  logic        de_q = 1'b0, hs_q = 1'b0, de_seen = 1'b0;
  logic [12:0] x_q = '0, w = 13'd1024;
  logic [9:0]  y = '0, h = 10'd480;
  wire  [12:0] x = de_q ? x_q + 13'd1 : 13'd0;       // this pixel's x while de
  always_ff @(posedge clk) begin
    de_q <= de;
    hs_q <= hs;
    if (de) x_q <= x;
    if (de_q && !de) w <= x_q + 13'd1;                // the line's display width
    if (de) de_seen <= 1'b1;
    if (hs && !hs_q) begin                            // once per line (either sync polarity)
      de_seen <= 1'b0;
      if (de_seen) y <= y + 10'd1;
      else begin
        if (y != 0) h <= y;                           // a line without display: the frame's display ended
        y <= '0;
      end
    end
  end
  // the box's origin: centred, x at least 16 (one character of fetch ahead)
  wire [12:0] x0 = (w > 13'd544) ? (w - 13'd512) >> 1 : 13'd16;
  wire [9:0]  y0 = (h > 10'd256) ? (h - 10'd256) >> 1 : 10'd0;
  wire [12:0] ox   = x - x0;                          // in the box: 0-511
  wire [12:0] ox_a = x + 13'd16 - x0;                 // the character being fetched
  wire [9:0]  oy   = y - y0;
  wire        in_y = de && oy < 10'd256;
  wire        in_x = ox < 13'd512;
  wire        fetch = in_y && ox_a < 13'd512;
  wire [3:0]  ph = ox_a[3:0];

  // ---- fetch: phase 0 the character, 1 hold it, 2 its font row, 3 hold it; 15 load for display
  logic [7:0] code = '0, fbyte = '0, bits = '0;
  logic       finv = 1'b0, inv = 1'b0, fval = 1'b0, val = 1'b0;
  wire  [6:0] c7 = (code[6:0] < 7'h20) ? 7'h20 : code[6:0];
  always_comb begin
    if (ph == 4'd0) ra = {2'b00, oy[7:4], ox_a[8:4]};
    else            ra = 11'h200 + {(c7 - 7'h20), oy[3:0]};
  end
  always_ff @(posedge clk) begin
    if (fetch) begin
      if (ph == 4'd1) code <= q;
      if (ph == 4'd3) begin fbyte <= q; finv <= code[7]; end
    end
    if (ph == 4'd15) begin bits <= fbyte; inv <= finv; val <= fetch; end
  end

  // ---- mix: white on dark blue; inverse dark blue on pale blue
  wire       box = on && in_y && in_x && val;
  wire       px  = bits[3'd7 - ox[3:1]];             // 1: the character's ink
  always_ff @(posedge clk) begin
    o_hs <= hs;
    o_vs <= vs;
    o_de <= de;
    if (box) begin
      o_r <= px ? (inv ? 8'd16 : 8'd240) : (inv ? 8'd200 : 8'd16);
      o_g <= px ? (inv ? 8'd32 : 8'd240) : (inv ? 8'd220 : 8'd32);
      o_b <= px ? (inv ? 8'd96 : 8'd240) : (inv ? 8'd255 : 8'd96);
    end else begin
      o_r <= r; o_g <= g; o_b <= b;
    end
  end
endmodule
