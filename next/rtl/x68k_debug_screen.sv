// X68000 for the Next: a self-timed debug screen for the HDMI output (720 x 480, 60 Hz, 27 MHz), independent of the
// core's video, so it shows what the core is doing even when its own picture doesn't. Eleven rows of boxes, top to
// bottom (flags: green = 1, red = 0; bits: white = 1, dark blue = 0, most significant first):
//   row 0  f0[0..7]     8 flags, f0[0] on the left
//   row 1  addr[23:0]   24 bits
//   row 2  f2[0..7]     8 flags
//   row 3  b3[7:0]      8 bits
//   row 4  b4[7:0]      8 bits
//   row 5  act[0..3]    4 activity lights: green if the input toggled within the last 0.3 s
//   row 6  f6[0..7]     8 flags
//   row 7  b7[15:0]     16 bits
//   row 8  f8[0..7]     8 flags
//   row 9  b9[15:0]     16 bits
//   row 10 f10[0..7]    8 flags
// Every input is asynchronous: synchronised here (multi-bit values may tear for a frame; it doesn't matter).
module x68k_debug_screen (
  input  logic        clk,           // 27 MHz
  input  logic [7:0]  f0,
  input  logic [23:0] addr,
  input  logic [7:0]  f2,
  input  logic [7:0]  b3,
  input  logic [7:0]  b4,
  input  logic [3:0]  act,
  input  logic [7:0]  f6,
  input  logic [15:0] b7,
  input  logic [7:0]  f8,
  input  logic [15:0] b9,
  input  logic [7:0]  f10,
  output logic        de, hs, vs,    // hs, vs active low (480p)
  output logic [7:0]  r, g, b
);
  // ---- inputs, each row synchronised on its own
  logic [7:0]  s0 [2], s2 [2], s3 [2], s4 [2], s6 [2];
  logic [23:0] sa [2];
  logic [15:0] s7 [2], s9 [2];
  logic [7:0]  s8 [2], s10 [2];
  logic [3:0]  a1, a2, a3;
  logic [22:0] act_t [4];
  always_ff @(posedge clk) begin
    s0[0] <= f0;   s0[1] <= s0[0];
    sa[0] <= addr; sa[1] <= sa[0];
    s2[0] <= f2;   s2[1] <= s2[0];
    s3[0] <= b3;   s3[1] <= s3[0];
    s4[0] <= b4;   s4[1] <= s4[0];
    s6[0] <= f6;   s6[1] <= s6[0];
    s7[0] <= b7;   s7[1] <= s7[0];
    s8[0] <= f8;   s8[1] <= s8[0];
    s9[0] <= b9;   s9[1] <= s9[0];
    s10[0] <= f10; s10[1] <= s10[0];
    a1 <= act; a2 <= a1; a3 <= a2;
    for (int i = 0; i < 4; i++)
      if (a3[i] != a2[i]) act_t[i] <= '1;
      else if (act_t[i] != 0) act_t[i] <= act_t[i] - 23'd1;
  end

  // ---- 720 x 480 timing (CEA-861 mode 2): 858 x 525
  logic [9:0] x, y;
  always_ff @(posedge clk) begin
    if (x == 10'd857) begin x <= '0; y <= (y == 10'd524) ? 10'd0 : y + 10'd1; end
    else x <= x + 10'd1;
  end
  wire act_area = x < 10'd720 && y < 10'd480;

  // ---- boxes: rows at y = 16 + 40 * row, 28 lines high
  localparam logic [23:0] GREEN = 24'h00E000, RED = 24'hE00000, WHITE = 24'hFFFFFF, BLUE = 24'h000080;
  logic [23:0] rgb;
  always_comb begin
    logic [9:0] rx;
    logic [3:0] row;
    logic       in_row;
    logic [4:0] i;
    rgb = 24'h101010;
    in_row = 1'b0; row = 4'd0; rx = '0; i = '0;
    for (int k = 0; k < 11; k++)
      if (y >= 10'(16 + 40 * k) && y < 10'(44 + 40 * k)) begin in_row = 1'b1; row = 4'(k); end
    if (in_row && x >= 10'd24) begin
      rx = x - 10'd24;
      case (row)
        4'd1: if (rx < 10'd672 && rx % 28 < 24) begin            // 24 boxes, 28-pixel pitch
                i = 5'(rx / 28); rgb = sa[1][5'd23 - i] ? WHITE : BLUE;
              end
        4'd7, 4'd9: if (rx < 10'd640 && rx % 40 < 32) begin      // 16 boxes, 40-pixel pitch
                i = 5'(rx / 40);
                rgb = ((row == 4'd7) ? s7[1][4'd15 - i[3:0]] : s9[1][4'd15 - i[3:0]]) ? WHITE : BLUE;
              end
        default: if (rx < 10'd512 && rx % 64 < 48) begin         // 8 boxes, 64-pixel pitch
                i = 5'(rx / 64);
                case (row)
                  4'd0: rgb = s0[1][i[2:0]] ? GREEN : RED;
                  4'd2: rgb = s2[1][i[2:0]] ? GREEN : RED;
                  4'd3: rgb = s3[1][3'd7 - i[2:0]] ? WHITE : BLUE;
                  4'd4: rgb = s4[1][3'd7 - i[2:0]] ? WHITE : BLUE;
                  4'd5: if (i < 5'd4) rgb = (act_t[i[1:0]] != 0) ? GREEN : RED;
                  4'd6: rgb = s6[1][i[2:0]] ? GREEN : RED;
                  4'd8: rgb = s8[1][i[2:0]] ? GREEN : RED;
                  default: rgb = s10[1][i[2:0]] ? GREEN : RED;    // row 10
                endcase
              end
      endcase
    end
  end
  always_ff @(posedge clk) begin
    de <= act_area;
    hs <= !(x >= 10'd736 && x < 10'd798);          // front porch 16, sync 62
    vs <= !(y >= 10'd489 && y < 10'd495);          // front porch 9, sync 6
    {r, g, b} <= act_area ? rgb : 24'h000000;
  end
endmodule
