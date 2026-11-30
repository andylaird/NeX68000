// A Mega Drive pad (read by sn_pads) as an X68000 joystick port, in the pad types MiSTer's X68000 core offers
// (its X68000.sv joystick section), chosen by mode (x68k_nextkbd: EXTEND + SYMBOL + 1-4 for port 1, 5-8 port 2):
//
//   0 2-button     {B, A, right, left, down, up}; START presses left + right, MODE up + down (the X68000 pads'
//                  convention for their extra buttons)
//   1 Mega Drive 3-button, through the X68000's port select line (str, the PPI's port C output):
//                  str low {START, A, -, -, down, up}, str high {C, B, right, left, down, up}, as a Mega Drive reads
//   2 Magical 6-button (Garou Densetsu 2): str low {X, C, right, left, down, up}, str high {B, A, Y, Z, 0, 0}
//                  (the two low lines held low, as MiSTer does: the pad's identification)
//   3 Capcom 6-button (CPSF-MD, Street Fighter II): str low {B, A, right, left, down, up},
//                  str high {START, Y, MODE, C, X, Z}
//
// MiSTer names the buttons 1-6; here they are the pad's A, B, C, X, Y, Z in that order. The port's lines are active
// low: pj = {pin 7, pin 6, right, left, down, up} as X68K_top's pJoyA (bit 4 trigger A, bit 5 trigger B).
module x68k_joy (
  input  logic        clk,
  input  logic [1:0]  mode,
  input  logic        str,            // the port's select line from the PPI (X68K_top pJoySelA / pJoySelB)
  input  logic [15:0] pad,            // sn_pads: 0 up, 1 down, 2 left, 3 right, 4 A, 5 B, 6 C, 7 START,
                                      // 8 X, 9 Y, 10 Z, 11 MODE; 1 = pressed
  output logic [5:0]  pj = '1
);
  wire u = pad[0], d = pad[1], l = pad[2], r = pad[3];
  wire a = pad[4], b = pad[5], c = pad[6], s = pad[7];
  wire x = pad[8], y = pad[9], z = pad[10], m = pad[11];

  always_ff @(posedge clk) begin
    unique case (mode)
      2'd0: pj <= ~{b, a, r | s, l | s, d | m, u | m};
      2'd1: pj <= str ? ~{c, b, r, l, d, u} : ~{s, a, 1'b1, 1'b1, d, u};
      2'd2: pj <= str ? ~{b, a, y, z, 1'b1, 1'b1} : ~{x, c, r, l, d, u};
      default: pj <= str ? ~{s, y, m, c, x, z} : ~{b, a, r, l, d, u};
    endcase
  end
endmodule
