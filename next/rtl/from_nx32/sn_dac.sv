// Analogue audio (spec section 15): a second-order sigma-delta modulator per side at 64 MHz, driving the Next's
// line-out pins, whose RC filters make the analogue signal. The 16-bit sample is held between 48 kHz updates.
module sn_dac (
  input  logic        clk,
  input  logic        rst,
  input  logic signed [15:0] sample,
  output logic        q
);
  // Two integrators, feedback of +/- full scale (2^15). Inputs are scaled to 7/8 to keep the loop stable.
  // The second integrator takes the first's new value (i1 + x - fb), which gives the noise shaping (1 - z^-1)^2. Taking
  // its old value instead (as this module first did) shapes the noise far less well: in-band noise about 73 dB below a
  // half-scale tone, heard as hiss on the line-out whenever anything plays, against about 91 dB now. Silence was quiet
  // either way. The integrators stay within +/-300,000 at full scale.
  logic signed [23:0] i1, i2;
  wire  signed [23:0] x  = 24'(sample) - (24'(sample) >>> 3);
  wire  signed [23:0] fb = q ? 24'sd32768 : -24'sd32768;
  wire  signed [23:0] i1_next = i1 + x - fb;
  wire  signed [23:0] i2_next = i2 + i1_next - fb;
  always_ff @(posedge clk) begin
    if (rst) begin i1 <= '0; i2 <= '0; q <= 1'b0; end
    else begin
      i1 <= i1_next;
      i2 <= i2_next;
      q  <= i2_next >= 0;
    end
  end
endmodule
