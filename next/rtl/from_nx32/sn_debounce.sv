// Synchronises and debounces an active-low button. `held` follows the button once it has been stable for
// CYCLES clocks; `pressed` pulses for one clock when it goes down.
module sn_debounce #(
  parameter int CYCLES = 640_000  // 10 ms at 64 MHz
) (
  input  logic clk,
  input  logic rst,
  input  logic btn_n,
  output logic held,
  output logic pressed
);
  logic [1:0] sync;
  logic [$clog2(CYCLES+1)-1:0] cnt;

  always_ff @(posedge clk) begin
    sync <= {sync[0], ~btn_n};
    pressed <= 1'b0;
    if (rst) begin
      held <= 1'b0;
      cnt  <= '0;
    end else if (sync[1] == held) begin
      cnt <= '0;
    end else if (cnt == CYCLES - 1) begin
      cnt     <= '0;
      held    <= sync[1];
      pressed <= sync[1];
    end else begin
      cnt <= cnt + 1'b1;
    end
  end
endmodule
