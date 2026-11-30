// X68000 for the Next: what is on a PS/2 pin pair (the Next's PS/2 port: the main pair, or pins 6 and 2 through a
// splitter): a keyboard, a mouse, or nothing. The board top probes both pairs before the X68000 starts (and on every
// reset), then routes the keyboard to the core's keyboard converter and the mouse to its mouse converter, so a
// keyboard alone, a mouse alone or both on a splitter all work, either way round.
//
// The probe is the standard reset: the host sends FF; a device acknowledges (FA), runs its self-test and sends AA
// (or FC, failed); a mouse then sends its ID, 00 (a keyboard sends nothing more). So:
//   no clock from the device within 25 ms of the request to send   -> nothing
//   AA / FC, then 00 within 50 ms                                   -> mouse
//   AA / FC, then nothing for 50 ms                                 -> keyboard
//   no AA / FC within 1.5 s of the reset                            -> nothing (or a device that didn't answer)
// The lines are released afterwards; the core's converters then reset the device again and set it up.
//
// Host to device (PS/2): hold clock low for over 100 us, pull data low (the start bit), release clock; the device
// clocks the frame and samples each bit on the clock's rising edge, so the host changes data after each falling edge:
// 8 data bits (LSB first), odd parity, stop (released); the device pulls data low on the 11th clock (acknowledge).
// Device to host: 11 bits, data valid at each falling edge: start (0), 8 data bits, parity, stop.
module x68k_ps2probe #(
  parameter int CLK_KHZ = 40_000
) (
  input  logic       clk,
  input  logic       run,             // 0: idle, lines released, result cleared; 1: probe (once)
  input  logic       clk_in,          // the pair's lines (asynchronous)
  input  logic       dat_in,
  output logic       clk_low,         // open drain: pull the line low
  output logic       dat_low,
  output logic       done,
  output logic [1:0] kind             // 0 nothing, 1 keyboard, 2 mouse
);
  localparam int US = CLK_KHZ / 1000;
  localparam int T_INHIBIT = 150 * US;          // clock held low before the request to send
  localparam int T_START   = 20 * US;           // data low, then clock released
  localparam int T_NOCLK   = 25_000 * US;       // no device: no clock within 25 ms (devices start within 15)
  localparam int T_BAT     = 1_500_000 * US;    // self-test result within 1.5 s
  localparam int T_ID      = 50_000 * US;       // a mouse's ID follows its AA at once
  localparam int T_FRAME   = 2_000 * US;        // a gap in a frame: start again

  // the device's clock, synchronised and filtered (8 equal samples), and its falling edges
  logic [2:0] cs, ds;
  logic [7:0] cf;
  logic       clk_f = 1'b1, fall;
  always_ff @(posedge clk) begin
    cs <= {cs[1:0], clk_in};
    ds <= {ds[1:0], dat_in};
    cf <= {cf[6:0], cs[2]};
    fall <= 1'b0;
    if (cf == 8'h00 && clk_f) begin clk_f <= 1'b0; fall <= 1'b1; end
    else if (cf == 8'hFF) clk_f <= 1'b1;
  end
  wire dat = ds[2];

  typedef enum logic [2:0] {S_IDLE, S_INHIBIT, S_START, S_TX, S_RX, S_DONE} state_t;
  state_t      st = S_IDLE;
  logic [26:0] t;                     // time in the state (or since the last event)
  logic [3:0]  n;                     // bit within the frame
  logic [10:0] sh;                    // frame being received
  logic [26:0] gap;                   // since the last clock edge (frames)
  logic        got_bat;
  localparam logic [7:0] CMD = 8'hFF;
  wire         parity = ~^CMD;        // odd parity

  always_ff @(posedge clk) begin
    if (!run) begin
      st <= S_IDLE; clk_low <= 1'b0; dat_low <= 1'b0; done <= 1'b0; kind <= 2'd0; got_bat <= 1'b0;
    end else begin
      t <= t + 27'd1;
      gap <= fall ? 27'd0 : (gap != '1 ? gap + 27'd1 : gap);
      unique case (st)
        S_IDLE:    begin st <= S_INHIBIT; t <= '0; clk_low <= 1'b1; dat_low <= 1'b0; end
        S_INHIBIT: if (t == 27'(T_INHIBIT)) begin st <= S_START; t <= '0; dat_low <= 1'b1; end
        S_START:   if (t == 27'(T_START)) begin st <= S_TX; t <= '0; n <= '0; clk_low <= 1'b0; end
        S_TX: begin
          if (fall) begin
            n <= n + 4'd1;
            if (n < 4'd8)       dat_low <= !CMD[n[2:0]];
            else if (n == 4'd8) dat_low <= !parity;
            else if (n == 4'd9) dat_low <= 1'b0;                  // stop: released
            else begin st <= S_RX; t <= '0; n <= '0; end          // the acknowledge clock
          end
          if (t == 27'(T_NOCLK)) begin st <= S_DONE; kind <= 2'd0; dat_low <= 1'b0; end   // nothing there
        end
        S_RX: begin
          if (gap == 27'(T_FRAME)) n <= '0;
          if (fall) begin
            sh <= {dat, sh[10:1]};
            n <= (n == 4'd10) ? 4'd0 : n + 4'd1;
            if (n == 4'd10) begin                                   // a byte: sh[8:1] with this stop bit
              logic [7:0] b;
              b = sh[9:2];
              if (!got_bat && (b == 8'hAA || b == 8'hFC)) begin got_bat <= 1'b1; t <= '0; end
              else if (got_bat && b == 8'h00) begin st <= S_DONE; kind <= 2'd2; end   // the mouse's ID
            end
          end
          if (got_bat && t == 27'(T_ID)) begin st <= S_DONE; kind <= 2'd1; end         // a keyboard
          if (!got_bat && t == 27'(T_BAT)) begin st <= S_DONE; kind <= 2'd0; end
        end
        S_DONE:    begin done <= 1'b1; clk_low <= 1'b0; dat_low <= 1'b0; end
        default:   st <= S_IDLE;
      endcase
    end
  end
endmodule
