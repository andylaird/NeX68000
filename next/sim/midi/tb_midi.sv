// Testbench: the MIDI controller (next/rtl/x68k_midi.sv, midiori's reduced YM3802 as em3802). The register writes of
// midiori's own test (gateware/midiori.py test()), then: the bytes on TxD (31,250 bps 8N1, decoded), the FIFO-empty
// interrupt and its vector, ICR clearing it, TSR, the general timer's interrupt and period, break, active sensing.
// Run: run_midi.ps1
`timescale 1ns/1ps
module tb_midi;
  logic clk = 0, ce = 0, rstn = 0;
  always #12.5 clk = !clk;                       // 40 MHz
  logic [1:0] div = 0;
  always @(posedge clk) begin div <= div + 1; ce <= (div == 2'd3); end   // 10 MHz, as the core's sys_ce

  logic [2:0] addr = 0;
  logic [7:0] din = 0, dout, ivect;
  logic       wr = 0, rd = 0, irq, txd;
  em3802 #(.sysclk(10000)) dut (.ADDR(addr), .DATIN(din), .DATOUT(dout), .DATWR(wr), .DATRD(rd), .INT(irq),
    .IVECT(ivect), .RxD(1'b1), .TxD(txd), .RxF(1'b1), .TxF(), .SYNC(), .CLICK(), .GPOUT(), .GPIN(8'hFF), .GPOE(),
    .gcountsft(1'b0), .ccountsft(1'b0), .mcountsft(1'b0), .clk, .ce, .rstn);

  int errors = 0, checks = 0;
  task automatic check(input bit ok, input string what);
    checks++;
    if (ok) $display("ok   %s", what); else begin errors++; $display("FAIL %s", what); end
  endtask

  // a CPU bus cycle: the strobe held for 4 system clock enables (400 ns), as a 68000 cycle at 10 MHz
  task automatic bus_wr(input logic [2:0] a, input logic [7:0] d);
    @(posedge clk); addr <= a; din <= d; wr <= 1;
    repeat (16) @(posedge clk); wr <= 0; repeat (8) @(posedge clk);
  endtask
  task automatic bus_rd(input logic [2:0] a, output logic [7:0] d);
    @(posedge clk); addr <= a; rd <= 1;
    repeat (8) @(posedge clk); d = dout; rd <= 0; repeat (8) @(posedge clk);
  endtask
  task automatic reg_wr(input logic [7:0] r, input logic [7:0] d);
    if (r[3:0] < 4) bus_wr(r[2:0], d); else begin bus_wr(3'd1, {4'd0, r[7:4]}); bus_wr(r[2:0], d); end
  endtask
  task automatic reg_rd(input logic [7:0] r, output logic [7:0] d);
    if (r[3:0] < 4) bus_rd(r[2:0], d); else begin bus_wr(3'd1, {4'd0, r[7:4]}); bus_rd(r[2:0], d); end
  endtask

  // ---- the serial line: decode 8N1 bytes at 32 us per bit
  logic [7:0] rx_q [$];
  int         frame_err = 0;
  initial begin
    forever begin
      logic [7:0] b;
      @(negedge txd);
      #16000;                                    // the middle of the start bit
      if (txd !== 1'b0) begin frame_err++; continue; end
      for (int i = 0; i < 8; i++) begin #32000; b[i] = txd; end
      #32000;
      if (txd !== 1'b1) frame_err++;
      rx_q.push_back(b);
    end
  end
  // the bit time, measured from the first byte's start bit to its stop bit
  realtime t_fall;
  initial begin @(negedge txd); t_fall = $realtime; end

  logic [7:0] v;
  realtime t0;
  initial begin
    repeat (20) @(posedge clk); rstn = 1; repeat (20) @(posedge clk);

    // midiori's test: IER set, then IC clears it
    reg_wr(8'h06, 8'hFF);
    bus_wr(3'd1, 8'h80); bus_wr(3'd1, 8'h00);
    check(dut.ier == 8'h00, "IC (RGR bit 7) resets IER");
    reg_rd(8'h34, v); check(v == 8'h04, $sformatf("R34 reads 04 (%02h)", v));
    reg_rd(8'h54, v); check(v[7:6] == 2'b11, $sformatf("TSR: FIFO empty and ready (%02h)", v));
    reg_wr(8'h04, 8'hE0);                        // vector offset 7
    reg_wr(8'h06, 8'h40);                        // FIFO-Tx empty interrupt only
    reg_wr(8'h55, 8'h01);                        // transmitter on
    reg_wr(8'h56, 8'h90); reg_wr(8'h56, 8'h3C); reg_wr(8'h56, 8'h7F);
    check(!irq && ivect == 8'hF0, $sformatf("no interrupt while sending; IVR = offset, source 8 (%02h)", ivect));
    reg_rd(8'h54, v); check(v[7] == 1'b0, "TSR: FIFO not empty while sending");

    // three bytes take 3 x 320 us
    t0 = $realtime;
    wait (rx_q.size() == 3);
    check(rx_q[0] == 8'h90 && rx_q[1] == 8'h3C && rx_q[2] == 8'h7F,
          $sformatf("TxD sent 90 3C 7F (%02h %02h %02h)", rx_q[0], rx_q[1], rx_q[2]));
    check(frame_err == 0, "start and stop bits in place");
    repeat (100) @(posedge clk);
    check(irq && ivect == {3'd7, 4'd6, 1'b0}, $sformatf("FIFO empty: INT, vector offset 7 source 6 (%02h)", ivect));
    reg_rd(8'h02, v); check(v[6], $sformatf("ISR bit 6 (%02h)", v));
    bus_wr(3'd3, 8'h40);                         // ICR: clear it
    check(!irq, "ICR clears the interrupt");

    // 16 bytes fill the FIFO (one goes straight to the shifter): TSR ready drops only past 16 waiting
    for (int i = 0; i < 17; i++) reg_wr(8'h56, 8'(i));
    reg_rd(8'h54, v); check(v[6] == 1'b0, $sformatf("TSR: FIFO full, not ready (%02h)", v));
    wait (rx_q.size() == 3 + 17);
    begin
      bit ok = 1;
      for (int i = 0; i < 17; i++) if (rx_q[3 + i] != 8'(i)) ok = 0;
      check(ok, "17 bytes through the FIFO in order");
    end
    bus_wr(3'd3, 8'hFF);

    // the general timer: 8 us ticks (CLKM = 1), reload 50 -> an interrupt every 51 ticks (408 us)
    reg_wr(8'h66, 8'h02);
    reg_wr(8'h06, 8'h80);
    reg_wr(8'h84, 8'd50); reg_wr(8'h85, 8'h80);
    wait (irq); bus_wr(3'd3, 8'h80);
    t0 = $realtime;
    wait (irq); #1;
    check(($realtime - t0) > 400_000 && ($realtime - t0) < 420_000,
          $sformatf("general timer period 408 us (%0.1f us)", ($realtime - t0) / 1000.0));
    check(ivect == {3'd7, 4'd7, 1'b0}, $sformatf("timer vector: source 7 (%02h)", ivect));
    reg_wr(8'h06, 8'h00); bus_wr(3'd3, 8'hFF);

    // break: TxD held low
    reg_wr(8'h55, 8'h09);
    repeat (40) @(posedge clk); check(txd == 1'b0, "break holds TxD low");
    reg_wr(8'h55, 8'h01);
    repeat (40) @(posedge clk); check(txd == 1'b1, "break off: TxD idle high");
    repeat (4000) @(posedge clk);
    rx_q.delete(); frame_err = 0;                // (the break decodes as a 00 byte with a framing error)

    // active sensing: 80 ms idle -> FE, and TSR idle
    reg_wr(8'h14, 8'h20);
    wait (rx_q.size() == 1);
    check(rx_q[0] == 8'hFE, $sformatf("active sensing sends FE after 80 ms idle (%02h)", rx_q[0]));
    reg_rd(8'h54, v); check(v[2], $sformatf("TSR: transmitter idle (%02h)", v));
    reg_wr(8'h56, 8'h55);
    wait (rx_q.size() == 2);
    repeat (40000) @(posedge clk);
    check(rx_q.size() == 2 && rx_q[1] == 8'h55, $sformatf("a byte after FE sent once (%0d bytes)", rx_q.size()));

    if (errors == 0) $display("PASSED: %0d checks, 0 errors", checks);
    else $display("FAILED: %0d checks, %0d errors", checks, errors);
    $finish;
  end
  initial begin #400_000_000; $display("FAIL timeout"); $finish; end
endmodule
