// Copied unchanged from NX32 Core/rtl/sn_tmds.sv (Core v0.25.0) for the SRAM test core.
// TMDS encoder (DVI 1.0, section 3.2): 8-bit pixel data, or 2 control bits during blanking, to a DC-balanced 10-bit
// symbol. Registered: q is the symbol for the inputs of the previous clock.
module sn_tmds (
  input  logic       clk,
  input  logic       de,     // 1: data period (d), 0: control period (c)
  input  logic [7:0] d,
  input  logic [1:0] c,      // {C1, C0}; on the blue channel {VSYNC, HSYNC}
  output logic [9:0] q
);
  logic signed [4:0] disparity = '0;   // running count of ones minus zeros, over the data symbols sent

  // Stage 1: transition-minimised 9-bit code
  logic [3:0] n1_d;
  logic       use_xnor;
  logic [8:0] qm;
  always_comb begin
    n1_d     = 4'($countones(d));
    use_xnor = (n1_d > 4) || (n1_d == 4 && !d[0]);
    qm[0]    = d[0];
    for (int i = 1; i < 8; i++) qm[i] = use_xnor ? !(qm[i-1] ^ d[i]) : (qm[i-1] ^ d[i]);
    qm[8]    = !use_xnor;
  end

  // Stage 2: DC balance
  logic [3:0] n1_q, n0_q;
  always_comb begin
    n1_q = 4'($countones(qm[7:0]));
    n0_q = 4'd8 - n1_q;
  end

  always_ff @(posedge clk) begin
    if (!de) begin
      disparity <= '0;
      unique case (c)
        2'b00: q <= 10'b1101010100;
        2'b01: q <= 10'b0010101011;
        2'b10: q <= 10'b0101010100;
        2'b11: q <= 10'b1010101011;
      endcase
    end else if (disparity == 0 || n1_q == n0_q) begin
      q         <= {!qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
      disparity <= qm[8] ? disparity + 5'(n1_q) - 5'(n0_q) : disparity + 5'(n0_q) - 5'(n1_q);
    end else if ((disparity > 0 && n1_q > n0_q) || (disparity < 0 && n0_q > n1_q)) begin
      q         <= {1'b1, qm[8], ~qm[7:0]};
      disparity <= disparity + 5'({qm[8], 1'b0}) + 5'(n0_q) - 5'(n1_q);
    end else begin
      q         <= {1'b0, qm[8], qm[7:0]};
      disparity <= disparity - 5'({!qm[8], 1'b0}) + 5'(n1_q) - 5'(n0_q);
    end
  end
endmodule
