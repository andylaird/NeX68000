// Boot simulation: the whole board top (x68k_next_top: MMCMs, video-clock switching, the core with fx68k and the SRAM
// memory system, VGA) with the 2M-word SRAM model preloaded as the KS3 firmware would load the card folder
// (next/tools/make_card.py): CGROM.BIN at page 192, IPLROM.BIN at page 240, little-endian. Main RAM, GVRAM and TVRAM
// start random, as real SRAM does.
//
// Checks, for the first few milliseconds of the IPL:
//   - the CPU leaves reset and fetches its reset vector from the IPL ROM (FF0000: SSP 00002000, PC 00FF0010)
//   - its bus keeps moving: no access waits more than 20 us for its acknowledge (a hang), and the CPU doesn't stop
//     (no bus access for 200 us: a halt, e.g. a double bus fault)
//   - where it goes: bus cycles by region (IPL ROM, main RAM, I/O, VRAM, ...)
//   - the video timing the IPL sets up: line and frame rate on the VGA sync pins
// Run: next/sim/top/run_boot.ps1 [-Ms N]   (N ms of simulated time, default 10). On the post-synthesis netlist
// (synth_sim_netlist.tcl): compile with NETLIST defined.
`timescale 1ps/1ps
module tb_next_boot;
  logic clk50 = 1'b0;
  always #10000 clk50 = !clk50;

  wire [20:0] ram_a;
  wire [15:0] ram_dq;
  wire        ram_cs_n, ram_oe_n, ram_we_n, ram_ub_n, ram_lb_n;
  wire [27:0] accel;
  wire        scl, sda, g0, g2, ps2c, ps2d, ps26, ps22;
  wire [7:0]  krow;
  wire [3:0]  hp, hn, vr, vg, vb;
  wire        hs, vs, vck, vckn, al, ar, ai, etx, ects, j7, jsel, cs0, cs1, sck, mosi;
  for (genvar i = 0; i < 16; i++) begin : g_pu
    pullup (ram_dq[i]);
  end
  pullup (ps2c); pullup (ps2d); pullup (ps26); pullup (ps22);      // no keyboard or mouse plugged in
  pullup (scl); pullup (sda);

`ifdef NETLIST
  x68k_next_top dut (                       // synthesised with POR_BITS = 8 (synth_sim_netlist.tcl)
`else
  x68k_next_top #(.POR_BITS(8)) dut (
`endif
    .clock_50_i(clk50), .btn_reset_n_i(1'b1), .btn_divmmc_n_i(1'b1), .btn_multiface_n_i(1'b1),
    .ram_addr_o(ram_a), .ram_data_io(ram_dq), .ram_cs_n_o(ram_cs_n), .ram_oe_n_o(ram_oe_n), .ram_we_n_o(ram_we_n),
    .ram_ub_n_o(ram_ub_n), .ram_lb_n_o(ram_lb_n),
    .accel_io(accel), .audioext_l_o(al), .audioext_r_o(ar), .audioint_o(ai), .i2c_scl_io(scl), .i2c_sda_io(sda),
    .esp_tx_o(etx), .esp_rx_i(1'b1), .esp_cts_n_o(ects), .esp_rtr_n_i(1'b1), .esp_gpio0_io(g0), .esp_gpio2_io(g2),
    .keyb_row_o(krow), .keyb_col_i(7'h7F), .ps2_clk_io(ps2c), .ps2_data_io(ps2d), .ps2_pin6_io(ps26),
    .ps2_pin2_io(ps22),
    .joyp1_i(1'b1), .joyp2_i(1'b1), .joyp3_i(1'b1), .joyp4_i(1'b1), .joyp6_i(1'b1), .joyp9_i(1'b1),
    .joyp7_o(j7), .joysel_o(jsel), .sd_cs0_n_o(cs0), .sd_cs1_n_o(cs1), .sd_sclk_o(sck), .sd_mosi_o(mosi),
    .sd_miso_i(1'b1), .hdmi_p_o(hp), .hdmi_n_o(hn), .rgb_r_o(vr), .rgb_g_o(vg), .rgb_b_o(vb),
    .hsync_o(hs), .vsync_o(vs), .vgaclk_o(vck), .vgaclkn_o(vckn));

  sram_model #(.AW(21)) u_ram (.a(ram_a), .dq(ram_dq), .ce_n(ram_cs_n), .oe_n(ram_oe_n), .we_n(ram_we_n),
                               .ub_n(ram_ub_n), .lb_n(ram_lb_n));

  // ---------------------------------------------------------------------------------------------- firmware preload
  logic [7:0] b [0:786431];                 // file buffer (the largest file: the CG ROM)
  task automatic load_file(input string path, input int page, input int expect_bytes);
    int fd, n;
    fd = $fopen(path, "rb");
    if (fd == 0) begin $display("FAIL cannot open %s", path); $finish; end
    n = $fread(b, fd, 0, expect_bytes);
    $fclose(fd);
    if (n != expect_bytes) begin $display("FAIL %s: read %0d bytes, expected %0d", path, n, expect_bytes); $finish; end
    for (int i = 0; i < expect_bytes / 2; i++) u_ram.m[page * 8192 + i] = {b[2*i+1], b[2*i]};   // little-endian
    $display("loaded %s at page %0d (SRAM word %06h)", path, page, page * 8192);
  endtask

  string card;
  initial begin
    if (!$value$plusargs("CARD=%s", card)) card = "../card/machines/x68000";
    for (int i = 0; i < (1 << 21); i++) u_ram.m[i] = 16'($urandom);
    load_file({card, "/CGROM.BIN"}, 192, 786432);
    load_file({card, "/IPLROM.BIN"}, 240, 131072);
  end

  // ---------------------------------------------------------------------------------------------- CPU bus monitor
  // at fx68k's ports (they survive in a netlist synthesised with its hierarchy kept): eab (A23-A1), ASn, eRWn, FC2-0;
  // iEdb (data to the CPU), oEdb (from it)
  wire        sclk  = dut.clk40;
  wire [23:0] a     = {dut.u_core.MPU.eab, 1'b0};
  wire        as_n  = dut.u_core.MPU.ASn;
  wire        rw_n  = dut.u_core.MPU.eRWn;
  wire [2:0]  fc    = {dut.u_core.MPU.FC2, dut.u_core.MPU.FC1, dut.u_core.MPU.FC0};
  wire [15:0] d_in  = dut.u_core.MPU.iEdb;
  wire [15:0] d_out = dut.u_core.MPU.oEdb;

  longint cycles = 0, reg_cnt [string];
  int     logged = 0, errors = 0;
  logic   as_q = 1'b1, cpu_started = 1'b0;
  logic [23:0] fetch5 = 'x;
  time    as_fall = 0, last_as = 0;
  logic [23:0] last_a;

  function automatic string region(input logic [23:0] ad);
    if (ad < 24'h200000)  return "main RAM";
    if (ad < 24'hC00000)  return "RAM above 2 MB";
    if (ad < 24'hE00000)  return "GVRAM";
    if (ad < 24'hE80000)  return "TVRAM";
    if (ad < 24'hF00000)  return "I/O";
    if (ad < 24'hFC0000)  return "CG ROM";
    if (ad < 24'hFE0000)  return "SCSI ROM area";
    return "IPL ROM";
  endfunction

  // data as it was during the cycle (when AS rises the bus mux has already let go of it)
  logic [15:0] d_in_c, d_out_c;
  always @(posedge sclk) if (!as_n) begin d_in_c <= d_in; d_out_c <= d_out; end

  always @(posedge sclk) begin
    as_q <= as_n;
    if (as_q && !as_n) begin                       // AS asserted
      as_fall <= $time;
      last_a <= a;
      if (!cpu_started) begin cpu_started <= 1'b1; $display("%t CPU out of reset: first bus cycle", $time); end
    end
    if (!as_q && as_n) begin                       // AS released: the cycle is complete
      cycles++;
      last_as <= $time;
      reg_cnt[region(last_a)]++;
      if (logged < 48) begin
        logged++;
        $display("%t  bus %4d  %s %06h  fc %0d  %s %04h", $time, cycles, rw_n ? "rd" : "WR", last_a, fc,
                 rw_n ? "->" : "<-", rw_n ? d_in_c : d_out_c);
      end
      // after the reset vector (4 reads) the first fetch must go to the vector's PC
      if (cycles == 5) fetch5 <= last_a;
    end
    if (!as_n && ($time - as_fall) > 20us && as_fall != 0) begin
      $display("%t FAIL bus hang: %s %06h waited 20 us for its acknowledge", $time, rw_n ? "read" : "write", last_a);
      errors++; report(); $finish;
    end
    if (cpu_started && as_n && last_as != 0 && ($time - last_as) > 200us) begin
      $display("%t FAIL the CPU stopped: no bus cycle for 200 us after %06h (halted?)", $time, last_a);
      errors++; report(); $finish;
    end
  end

  // the reset vector values, checked as they are read
  logic [15:0] vec [4];
  int          vec_n = 0;
  always @(posedge sclk) if (!as_q && as_n && vec_n < 4) begin
    vec[vec_n] <= d_in_c; vec_n <= vec_n + 1;
  end

  // ---------------------------------------------------------------------------------------------- video monitor
  time hs_last = 0, vs_last = 0, hs_per = 0, vs_per = 0;
  longint hs_n = 0, vs_n = 0;
  logic hs_q = 1'b1, vs_q = 1'b1;
  always @(hs) if (hs !== hs_q) begin
    if (hs === 1'b0 && hs_q === 1'b1) begin if (hs_last != 0) hs_per = $time - hs_last; hs_last = $time; hs_n++; end
    hs_q = hs;
  end
  always @(vs) if (vs !== vs_q) begin
    if (vs === 1'b0 && vs_q === 1'b1) begin
      if (vs_last != 0) vs_per = $time - vs_last;
      vs_last = $time; vs_n++;
      $display("%t vsync %0d%s", $time, vs_n, vs_per ? $sformatf(": frame %.3f ms (%.2f Hz), line %.3f us (%.2f kHz)",
               vs_per / 1.0e9, 1.0e12 / vs_per, hs_per / 1.0e6, 1.0e9 / hs_per) : "");
    end
    vs_q = vs;
  end

  // ---------------------------------------------------------------------------------------------- progress, end
  task automatic report();
    $display("---- %t: %0d bus cycles", $time, cycles);
    foreach (reg_cnt[k]) $display("     %-16s %0d", k, reg_cnt[k]);
`ifdef NETLIST
    $display("     video: %0d lines, %0d frames", hs_n, vs_n);
`else
    $display("     video: %0d lines, %0d frames; scan_ready %b, scan_mode %h, dot clock family %0d",
             hs_n, vs_n, dut.scan_ready, dut.active_mode, dut.dot_sel);
`endif
    $display("     SRAM model timing violations: %0d", u_ram.violations);
  endtask

  int ms;
  initial begin
    if (!$value$plusargs("MS=%d", ms)) ms = 10;
    for (int t = 1; t <= ms; t++) begin
      #1ms;
      $display("%t progress: %0d ms, %0d bus cycles, last %06h (%s)", $time, t, cycles, last_a, region(last_a));
    end
    if (!cpu_started) begin $display("FAIL the CPU never left reset"); errors++; end
    else if (vec_n == 4) begin
      $display("reset vector: SSP %04h%04h PC %04h%04h; first fetch at %06h", vec[0], vec[1], vec[2], vec[3], fetch5);
      if ({vec[0], vec[1]} != 32'h00002000 || {vec[2], vec[3]} != 32'h00FF0010 || fetch5 != 24'hFF0010) begin
        $display("FAIL reset vector differs from the IPL ROM's (SSP 00002000, PC 00FF0010)"); errors++;
      end
    end
    if (u_ram.violations) errors++;
    report();
    $display("%s", errors ? "FAILED" : "PASSED (no hang, no halt, reset vector from the IPL ROM)");
    $finish;
  end
endmodule
