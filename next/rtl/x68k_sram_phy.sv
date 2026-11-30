// X68000 on the ZX Spectrum Next KS3: the SRAM interface (IS61WV204816BLL-10, 2M x 16).
//
// The interface measured on the board with sramtest/ (docs/x68000-next-memory-subsystem.md, section 3), less the
// test core's phase-swept capture: one access per 2-clock slot at 80 MHz (25 ns), reads and writes alike; every
// output through an ODDR; OE, WE and the data output enable switch half a clock into the slot; read data captured in
// the IOB at the slot's end (measured margins: at least 12.5 ns early, 10.4 ns late).
//
//   slot clock   :  0             0.5           1             1.5           2 (next slot)
//   read : OE_n  :  1 (0 if a read came before)  0 .........................  0
//   write: WE_n  :  1             0             0             1
//          drive :  off           on            on            on           (off at 2 if a read follows)
//
// Requests are taken in order (op_ready: the op is taken this clock); read data comes back in order on rsp_valid,
// 3 clocks after the op is taken.
module x68k_sram_phy (
  input  logic        clk,
  input  logic        rst,
  input  logic        op_valid,
  output logic        op_ready,
  input  logic        op_we,
  input  logic [20:0] op_addr,
  input  logic [15:0] op_wdata,
  input  logic [1:0]  op_be,        // write byte enables: bit 1 upper (even) byte, bit 0 lower (odd) byte
  output logic        rsp_valid,
  output logic [15:0] rsp_data,

  output wire  [20:0] ram_addr_o,
  inout  wire  [15:0] ram_data_io,
  output wire         ram_cs_n_o,
  output wire         ram_oe_n_o,
  output wire         ram_we_n_o,
  output wire         ram_ub_n_o,
  output wire         ram_lb_n_o
);
  logic busy, cur_we, ph;
  wire  last = !busy || ph;
  assign op_ready = op_valid && last && !rst;

  logic n_busy, n_we, n_ph;
  always_comb begin
    if (op_ready)         begin n_busy = 1'b1; n_ph = 1'b0; n_we = op_we;  end
    else if (busy && !ph) begin n_busy = 1'b1; n_ph = 1'b1; n_we = cur_we; end
    else                  begin n_busy = 1'b0; n_ph = 1'b0; n_we = 1'b0;   end
  end
  always_ff @(posedge clk) begin
    if (rst) begin busy <= 1'b0; ph <= 1'b0; cur_we <= 1'b0; end
    else     begin busy <= n_busy; ph <= n_ph; cur_we <= n_we; end
  end

  // {D2, D1} for the coming clock
  logic [1:0] oe_d, we_d, t_d;
  always_comb begin
    oe_d = 2'b11; we_d = 2'b11; t_d = 2'b11;
    if (n_busy && !n_we) oe_d = (!n_ph && !(busy && !cur_we)) ? 2'b01 : 2'b00;
    if (n_busy && n_we) begin
      if (!n_ph) begin we_d = 2'b01; t_d = 2'b01; end
      else       begin we_d = 2'b10; t_d = 2'b00; end
    end
  end

  logic [20:0] a_q;
  logic [1:0]  be_q;
  logic [15:0] w_q;
  wire  [20:0] a_n  = op_ready ? op_addr : a_q;
  wire  [1:0]  be_n = op_ready ? (op_we ? op_be : 2'b11) : be_q;
  wire  [15:0] w_n  = op_ready ? op_wdata : w_q;
  always_ff @(posedge clk) begin a_q <= a_n; be_q <= be_n; w_q <= w_n; end

  generate
    for (genvar i = 0; i < 21; i++) begin : g_addr
      wire q;
      ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u (
        .Q(q), .C(clk), .CE(1'b1), .D1(a_n[i]), .D2(a_n[i]), .R(1'b0), .S(1'b0));
      OBUF u_ob (.I(q), .O(ram_addr_o[i]));
    end
  endgenerate
  wire oe_q, we_q, ub_q, lb_q;
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_oe (
    .Q(oe_q), .C(clk), .CE(1'b1), .D1(oe_d[0]), .D2(oe_d[1]), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_we (
    .Q(we_q), .C(clk), .CE(1'b1), .D1(we_d[0]), .D2(we_d[1]), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_ub (
    .Q(ub_q), .C(clk), .CE(1'b1), .D1(!be_n[1]), .D2(!be_n[1]), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_lb (
    .Q(lb_q), .C(clk), .CE(1'b1), .D1(!be_n[0]), .D2(!be_n[0]), .R(1'b0), .S(1'b0));
  OBUF u_ob_oe (.I(oe_q), .O(ram_oe_n_o));
  OBUF u_ob_we (.I(we_q), .O(ram_we_n_o));
  OBUF u_ob_ub (.I(ub_q), .O(ram_ub_n_o));
  OBUF u_ob_lb (.I(lb_q), .O(ram_lb_n_o));
  OBUF u_ob_cs (.I(1'b0), .O(ram_cs_n_o));

  wire [15:0] din;
  (* IOB = "TRUE" *) logic [15:0] cap_q;
  generate
    for (genvar i = 0; i < 16; i++) begin : g_dq
      wire dq_o, dq_t;
      ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_d (
        .Q(dq_o), .C(clk), .CE(1'b1), .D1(w_n[i]), .D2(w_n[i]), .R(1'b0), .S(1'b0));
      ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) u_t (
        .Q(dq_t), .C(clk), .CE(1'b1), .D1(t_d[0]), .D2(t_d[1]), .R(1'b0), .S(1'b0));
      IOBUF u_io (.I(dq_o), .T(dq_t), .O(din[i]), .IO(ram_data_io[i]));
    end
  endgenerate
  always_ff @(posedge clk) cap_q <= din;   // sampled at the slot's end (2 clocks after the address)

  // a read taken at edge E is sampled at edge E+2 into cap_q, so it is valid in the clock after edge E+2
  logic [2:0] rd_sr;
  always_ff @(posedge clk) begin
    if (rst) rd_sr <= '0;
    else     rd_sr <= {rd_sr[1:0], op_ready && !op_we};
  end
  assign rsp_valid = rd_sr[2];
  assign rsp_data  = cap_q;
endmodule
