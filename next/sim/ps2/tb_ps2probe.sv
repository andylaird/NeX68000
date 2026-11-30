// Testbench: x68k_ps2probe against PS/2 device models: a keyboard, a mouse, nothing, and a mouse with a slow
// self-test. Each device model receives the host's command as a real device does (it generates the clock, reads each
// bit while the clock is high, checks the parity and acknowledges), then answers a reset: FA, its self-test result
// AA after a delay, and (a mouse) its ID 00. Checks: the command each device received is FF with good framing, and
// the probe's verdict.
// Run: run_ps2.ps1
`timescale 1ns/1ps
module tb_ps2probe;
  logic clk = 0;
  always #12.5 clk = !clk;            // 40 MHz
  logic run = 0;

  int errors = 0, checks = 0;
  task automatic check(input bit ok, input string what);
    checks++;
    if (ok) $display("ok   %s", what); else begin errors++; $display("FAIL %s", what); end
  endtask

  // ---- one PS/2 device on an open-drain pair (clock, data) with pull-ups
  // kind: 0 none, 1 keyboard, 2 mouse; bat_us: self-test time
  localparam int HALF = 40_000;       // half clock period, ns (12.5 kHz)
  logic [1:0] kind [4] = '{2'd1, 2'd2, 2'd0, 2'd2};
  int         bat_us [4] = '{300_000, 200_000, 0, 900_000};
  wire  [3:0] pclk, pdat;
  logic [3:0] dev_clk_low = '0, dev_dat_low = '0;
  wire  [3:0] h_clk_low, h_dat_low, done;
  wire  [1:0] verdict [4];
  logic [7:0] got_cmd [4];
  logic [3:0] got_ok = '0;
  for (genvar i = 0; i < 4; i++) begin : g
    assign pclk[i] = (h_clk_low[i] || dev_clk_low[i]) ? 1'b0 : 1'b1;   // pull-ups
    assign pdat[i] = (h_dat_low[i] || dev_dat_low[i]) ? 1'b0 : 1'b1;
    x68k_ps2probe #(.CLK_KHZ(40_000)) dut (.clk, .run, .clk_in(pclk[i]), .dat_in(pdat[i]),
      .clk_low(h_clk_low[i]), .dat_low(h_dat_low[i]), .done(done[i]), .kind(verdict[i]));

    task automatic send_byte(input logic [7:0] b);
      logic [10:0] f;
      f = {1'b1, ~^b, b, 1'b0};
      for (int k = 0; k < 11; k++) begin
        dev_dat_low[i] = !f[k];
        #(HALF / 2); dev_clk_low[i] = 1; #HALF; dev_clk_low[i] = 0; #(HALF / 2);
      end
      dev_dat_low[i] = 0;
    endtask

    initial begin
      if (kind[i] != 0) forever begin
        logic [9:0] r;
        // a request to send: the host holds the clock low for over 100 us, then data low and clock released
        wait (pclk[i] === 1'b0 && !dev_clk_low[i]);       // the clock held low by the host (a level, as a device sees it)
        #100_000;
        if (pclk[i] !== 1'b0) continue;
        wait (pclk[i] === 1'b1);
        if (pdat[i] !== 1'b0) continue;
        #200_000;                                    // devices start clocking within 15 ms; here 0.2 ms
        for (int k = 0; k < 10; k++) begin           // 8 data bits, parity, stop: read while the clock is high
          dev_clk_low[i] = 1; #HALF; dev_clk_low[i] = 0; #(HALF / 2);
          r[k] = pdat[i]; #(HALF / 2);
        end
        dev_dat_low[i] = 1;                          // acknowledge
        dev_clk_low[i] = 1; #HALF; dev_clk_low[i] = 0; #HALF; dev_dat_low[i] = 0;
        got_cmd[i] = r[7:0];
        got_ok[i] = (r[8] == ~^r[7:0]) && r[9];
        #1_000_000;
        send_byte(8'hFA);
        if (r[7:0] == 8'hFF) begin
          #(bat_us[i] * 1000);
          send_byte(8'hAA);
          if (kind[i] == 2) begin #500_000; send_byte(8'h00); end
        end
      end
    end
  end

  initial begin
    #1000 run = 1;
    wait (&done);
    for (int i = 0; i < 4; i++) begin
      string nm;
      nm = (kind[i] == 1) ? "keyboard" : (kind[i] == 2) ? "mouse" : "nothing";
      check(verdict[i] == kind[i], $sformatf("pair %0d (%s, self-test %0d ms): probe says %0d", i, nm, bat_us[i] / 1000,
                                             verdict[i]));
      if (kind[i] != 0)
        check(got_cmd[i] == 8'hFF && got_ok[i], $sformatf("pair %0d received %02h, parity and stop %s", i,
                                                         got_cmd[i], got_ok[i] ? "good" : "BAD"));
    end
    check(h_clk_low == 0 && h_dat_low == 0, "all lines released after the probe");
    // again, as on an X68000 reset
    run = 0; #1000 run = 1;
    wait (&done);
    check(verdict[0] == 1 && verdict[1] == 2 && verdict[2] == 0 && verdict[3] == 2,
          $sformatf("the same verdicts on a second probe (%0d %0d %0d %0d at %0t)", verdict[0], verdict[1], verdict[2],
                    verdict[3], $time));
    if (errors == 0) $display("PASSED: %0d checks, 0 errors", checks);
    else $display("FAILED: %0d checks, %0d errors", checks, errors);
    $finish;
  end
  initial begin #6s; $display("FAIL timeout"); $finish; end
endmodule
