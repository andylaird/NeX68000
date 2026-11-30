// Two Mega Drive pads (spec section 17), read as the Next core's md6_joystick_connector_x2 does: the ports share the
// six input lines; joy_sel picks the port and pin 7 is the pads' select line. One state step every ~4.57 us (292
// clocks at 64 MHz): steps 0-15 read both ports (select low, high, low, high, low with the 6-button handshake),
// steps 16-511 rest, so each port is read about every 2.3 ms, long enough for a 6-button pad to reset its counter.
//
// Outputs in the JOY register layout: bits 0-3 up, down, left, right; 4-7 A, B, C, Start; 8-11 X, Y, Z, Mode;
// bit 14 a Mega Drive pad answered; bit 15 it is a 6-button pad. All 1 = pressed or detected.
module sn_pads #(
  parameter int STEP = 292
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        p1_n, p2_n, p3_n, p4_n, p6_n, p9_n,   // the shared input lines (active low)
  output logic        p7,                                   // the pads' select line
  output logic        sel,                                  // 0 left port, 1 right port
  output logic [15:0] joy0,
  output logic [15:0] joy1
);
  logic [8:0]  state;
  logic [8:0]  div;
  wire         en   = (div == 9'(STEP - 1));
  wire         rest = |state[8:4];
  logic [5:0]  in_q;                                       // {9, 6, 1, 2, 3, 4}, synchronised
  logic [5:0]  in_s;
  always_ff @(posedge clk) begin
    in_s <= {p9_n, p6_n, p1_n, p2_n, p3_n, p4_n};
    in_q <= in_s;
  end
  assign p7  = rest | state[1];
  assign sel = state[0];

  // Per port, active low as on the pins: MODE X Z Y START A C B U D L R
  logic [11:0] l_n, r_n;
  logic        l6_n, r6_n, l_md, r_md;
  wire         j1 = in_q[3], j2 = in_q[2], j3 = in_q[1], j4 = in_q[0], j6 = in_q[4], j9 = in_q[5];

  always_ff @(posedge clk) begin
    if (rst) begin
      state <= 9'b111110000; div <= '0;
      l_n <= '1; r_n <= '1; l_md <= 1'b0; r_md <= 1'b0;
      joy0 <= '0; joy1 <= '0;
    end else begin
      div <= en ? 9'd0 : div + 1'b1;
      if (en) begin
        state <= state + 1'b1;
        if (!rest) begin
          unique case (state[3:0])
            4'b0000: begin l6_n <= 1'b1; l_n <= '1; r6_n <= 1'b1; r_n <= '1; l_md <= 1'b0; r_md <= 1'b0; end
            // select low: a Mega Drive pad pulls left and right low, and gives A and Start on pins 6 and 9
            4'b0100: if (!j3 && !j4) begin l_n[7:6] <= {j9, j6}; l_md <= 1'b1; end
            4'b0101: if (!j3 && !j4) begin r_n[7:6] <= {j9, j6}; r_md <= 1'b1; end
            // select high: the directions, B and C
            4'b0110: l_n[5:0] <= {j9, j6, j1, j2, j3, j4};
            4'b0111: r_n[5:0] <= {j9, j6, j1, j2, j3, j4};
            // third select low: a 6-button pad pulls up and down low
            4'b1000: l6_n <= j1 | j2;
            4'b1001: r6_n <= j1 | j2;
            // then high: X, Y, Z and Mode on the direction lines
            4'b1010: if (!l6_n) l_n[11:8] <= {j4, j3, j1, j2};
            4'b1011: if (!r6_n) r_n[11:8] <= {j4, j3, j1, j2};
            default: ;
          endcase
        end else if (state == 9'd16) begin
          // a reading done: publish in the JOY layout (only a pad that answered as a Mega Drive pad counts)
          joy0 <= l_md ? {!l6_n, l_md, 2'b00, ~l_n[11], ~l_n[9], ~l_n[8], ~l_n[10],
                          ~l_n[7], ~l_n[5], ~l_n[4], ~l_n[6], ~l_n[0], ~l_n[1], ~l_n[2], ~l_n[3]} : 16'd0;
          joy1 <= r_md ? {!r6_n, r_md, 2'b00, ~r_n[11], ~r_n[9], ~r_n[8], ~r_n[10],
                          ~r_n[7], ~r_n[5], ~r_n[4], ~r_n[6], ~r_n[0], ~r_n[1], ~r_n[2], ~r_n[3]} : 16'd0;
        end
      end
    end
  end
endmodule
