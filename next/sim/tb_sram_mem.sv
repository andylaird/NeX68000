// Testbench: x68k_sram_mem (with its PHY and Xilinx IO primitives) against sram_model (the full 2M words), checked
// against a canonical reference model of X68000 memory: main RAM, GVRAM as canonical words, TVRAM, ROM.
//
//   1  CPU operations in every region (reads, byte writes, masked read-modify-writes), each read checked
//   2  GVRAM display fills in each mode (16 / 256 / 65,536 colours, 1024 x 1024), both port sets, cache read back
//      over vclk and checked nibble by nibble against what each port shows
//   3  TVRAM fills, both ports
//   4  fast clear (pages merged and separate), checked by CPU reads and a fill
//   5  raster copy (some planes), checked by CPU reads
//   6  stress: random CPU traffic with display ports changing lines continuously, then all fills checked again
//   7  the whole SRAM compared with the reference model through the bank-packing map
`timescale 1ps/1ps
module tb_sram_mem;
  localparam time TCLK = 12500, TSYS = 25000, TV = 37037;   // 80 MHz, 40 MHz, 27 MHz (unrelated)
  logic clk = 1'b0, sysclk = 1'b0, vclk = 1'b0;
  // clk and sysclk = clk / 2 with aligned rising edges, as from one MMCM
  initial forever begin #(TCLK/2) clk = 1'b1; sysclk = !sysclk; #(TCLK/2) clk = 1'b0; end
  always #(TV/2)   vclk = !vclk;
  logic rst = 1'b1;

  // ---- DUT
  logic [22:0] b_addr = '0;
  logic [15:0] b_wdat = '0, b_rmwmsk = '0;
  wire  [15:0] b_rdat;
  logic        b_rd = 1'b0;
  logic [1:0]  b_wr = '0, b_rmw = '0;
  wire         b_ack;
  logic [23:0] g_addr [8];
  logic [7:0]  g_rd = '0;
  wire  [15:0] g_rdat [8];
  logic [1:0]  gmode = 2'b00;
  logic        memres = 1'b0;
  logic [21:0] t_addr [2];
  logic [1:0]  t_rd = '0;
  wire  [15:0] t_rdat [2][4];
  logic [23:8] c_addr [4];
  logic [3:0]  c_clear = '0;
  logic [16:0] cpy_src = '0, cpy_dst = '0;
  logic [3:0]  cpy_plane = '0;
  logic        cpy_req = 1'b0;
  wire         cpy_ack, initdone;
  logic [20:0] aux_addr = '0;
  logic [15:0] aux_wdat = '0;
  logic        aux_req = 1'b0, aux_we = 1'b0;
  wire  [15:0] aux_rdat;
  wire         aux_ack;
  wire  [20:0] ram_a;
  wire  [15:0] ram_dq;
  wire         ram_cs_n, ram_oe_n, ram_we_n, ram_ub_n, ram_lb_n;
  initial begin
    for (int p = 0; p < 8; p++) g_addr[p] = 24'h740000;
    for (int t = 0; t < 2; t++) t_addr[t] = 22'h1C0000;
    for (int c = 0; c < 4; c++) c_addr[c] = 16'hFFFF;
  end

  x68k_sram_mem dut (
    .clk, .rst, .vclk, .sclk(sysclk),
    .b_addr, .b_wdat, .b_rdat, .b_rd, .b_wr, .b_rmw, .b_rmwmsk, .b_ack,
    .g00_addr(g_addr[0]), .g01_addr(g_addr[1]), .g02_addr(g_addr[2]), .g03_addr(g_addr[3]),
    .g10_addr(g_addr[4]), .g11_addr(g_addr[5]), .g12_addr(g_addr[6]), .g13_addr(g_addr[7]),
    .g00_rd(g_rd[0]), .g01_rd(g_rd[1]), .g02_rd(g_rd[2]), .g03_rd(g_rd[3]),
    .g10_rd(g_rd[4]), .g11_rd(g_rd[5]), .g12_rd(g_rd[6]), .g13_rd(g_rd[7]),
    .g00_rdat(g_rdat[0]), .g01_rdat(g_rdat[1]), .g02_rdat(g_rdat[2]), .g03_rdat(g_rdat[3]),
    .g10_rdat(g_rdat[4]), .g11_rdat(g_rdat[5]), .g12_rdat(g_rdat[6]), .g13_rdat(g_rdat[7]),
    .gmode, .memres,
    .t0_addr(t_addr[0]), .t1_addr(t_addr[1]), .t0_rd(t_rd[0]), .t1_rd(t_rd[1]),
    .t0_rdat0(t_rdat[0][0]), .t0_rdat1(t_rdat[0][1]), .t0_rdat2(t_rdat[0][2]), .t0_rdat3(t_rdat[0][3]),
    .t1_rdat0(t_rdat[1][0]), .t1_rdat1(t_rdat[1][1]), .t1_rdat2(t_rdat[1][2]), .t1_rdat3(t_rdat[1][3]),
    .g0_caddr(c_addr[0]), .g1_caddr(c_addr[1]), .g2_caddr(c_addr[2]), .g3_caddr(c_addr[3]),
    .g0_clear(c_clear[0]), .g1_clear(c_clear[1]), .g2_clear(c_clear[2]), .g3_clear(c_clear[3]),
    .cpy_src, .cpy_dst, .cpy_plane, .cpy_req, .cpy_ack,
    .aux_addr, .aux_wdat, .aux_req, .aux_we, .aux_rdat, .aux_ack, .initdone,
    .ram_addr_o(ram_a), .ram_data_io(ram_dq), .ram_cs_n_o(ram_cs_n), .ram_oe_n_o(ram_oe_n),
    .ram_we_n_o(ram_we_n), .ram_ub_n_o(ram_ub_n), .ram_lb_n_o(ram_lb_n));

  for (genvar i = 0; i < 16; i++) begin : g_pu
    pullup (ram_dq[i]);
  end
  sram_model #(.AW(21)) u_ram (.a(ram_a), .dq(ram_dq), .ce_n(ram_cs_n), .oe_n(ram_oe_n), .we_n(ram_we_n),
                               .ub_n(ram_ub_n), .lb_n(ram_lb_n));

  // ---- reference model
  logic [15:0] r_main [1 << 20];
  logic [15:0] r_gv   [1 << 18];      // canonical
  logic [15:0] r_tv   [1 << 18];
  logic [15:0] r_rom  [1 << 19];     // X68000 F00000-FFFFFF; the SCSI area (index 60000-6FFFF) is not stored
  logic [15:0] r_spare [1 << 16];
  // SRAM word of ROM index i (-1: not stored)
  function automatic int rom_sram(input int i);
    if (i < 32'h60000) return 32'h180000 + i;
    if (i >= 32'h70000) return 32'h1E0000 + (i - 32'h70000);
    return -1;
  endfunction
  int errors = 0, checks = 0;

  function automatic logic [20:0] gv_sram(input logic [1:0] bank, input logic [17:0] w);
    return {1'b1, 2'b00, bank, w[17:2]};
  endfunction

  // load the SRAM (backdoor) from the reference model
  task automatic load_all();
    for (int i = 0; i < (1 << 20); i++) u_ram.m[i] = r_main[i];
    for (int i = 0; i < (1 << 18); i++) u_ram.m[21'h140000 + i] = r_tv[i];
    for (int i = 0; i < (1 << 19); i++) if (rom_sram(i) >= 0) u_ram.m[rom_sram(i)] = r_rom[i];
    for (int i = 0; i < (1 << 16); i++) u_ram.m[21'h1F0000 + i] = r_spare[i];
    for (int w = 0; w < (1 << 18); w++)
      for (int b = 0; b < 4; b++) begin
        logic [20:0] a;
        logic [15:0] sw, cw;
        a = gv_sram(2'(b), 18'(w));
        sw = u_ram.m[a]; cw = r_gv[w];
        for (int i = 0; i < 4; i++) sw[4 * (w & 3) + i] = cw[4 * b + i];
        u_ram.m[a] = sw;
      end
  endtask

  task automatic compare_all(input string what);
    int bad = 0;
    for (int i = 0; i < (1 << 20); i++) if (u_ram.m[i] !== r_main[i]) begin
      if (bad < 5) $display("  %s: main %05x sram %04x model %04x", what, i, u_ram.m[i], r_main[i]); bad++; end
    for (int i = 0; i < (1 << 18); i++) if (u_ram.m[21'h140000 + i] !== r_tv[i]) begin
      if (bad < 5) $display("  %s: tv %05x sram %04x model %04x", what, i, u_ram.m[21'h140000 + i], r_tv[i]); bad++; end
    for (int i = 0; i < (1 << 19); i++) if (rom_sram(i) >= 0 && u_ram.m[rom_sram(i)] !== r_rom[i]) begin
      if (bad < 5) $display("  %s: rom %05x", what, i); bad++; end
    for (int i = 0; i < (1 << 16); i++) if (u_ram.m[21'h1F0000 + i] !== r_spare[i]) begin
      if (bad < 5) $display("  %s: spare %04x", what, i); bad++; end
    for (int w = 0; w < (1 << 18); w++)
      for (int b = 0; b < 4; b++) begin
        logic [15:0] sw, cw;
        logic [3:0]  sn, cn;
        sw = u_ram.m[gv_sram(2'(b), 18'(w))]; sn = sw >> (4 * (w & 3));
        cw = r_gv[w];                          cn = cw >> (4 * b);
        if (sn !== cn) begin
          if (bad < 5) $display("  %s: gv %05x bank %0d sram %x model %x", what, w, b, sn, cn); bad++; end
      end
    if (bad) begin $display("FAIL %s: %0d words differ", what, bad); errors += bad; end
    else $display("ok   %s: whole SRAM matches the model", what);
  endtask

  // ---- CPU bus (system clock)
  typedef enum {OP_RD, OP_WR, OP_RMW} op_t;
  task automatic cpu(input op_t op, input logic [22:0] a, input logic [15:0] d = 0, input logic [1:0] be = 2'b11,
                     input logic [15:0] msk = 16'hFFFF, output logic [15:0] q);
    @(posedge sysclk);
    b_addr <= a; b_wdat <= d; b_rmwmsk <= msk;
    b_rd <= (op == OP_RD); b_wr <= (op == OP_WR) ? be : 2'b00; b_rmw <= (op == OP_RMW) ? be : 2'b00;
    do @(posedge sysclk); while (!b_ack);
    q = b_rdat;
    b_rd <= 1'b0; b_wr <= 2'b00; b_rmw <= 2'b00;
    @(posedge sysclk);
  endtask

  // the model's view of one CPU operation; returns the expected read data
  function automatic logic [15:0] model_op(input op_t op, input logic [22:0] a, input logic [15:0] d,
                                           input logic [1:0] be, input logic [15:0] msk);
    logic [15:0] m, old;
    m = (op == OP_RMW) ? (msk & {{8{be[1]}}, {8{be[0]}}}) : {{8{be[1]}}, {8{be[0]}}};
    if (a[22:20] == 3'b000) begin
      old = r_main[a[19:0]];
      if (op != OP_RD) r_main[a[19:0]] = (old & ~m) | (d & m);
      return old;
    end else if (a[22:18] == 5'b11100) begin
      old = r_tv[a[17:0]];
      if (op != OP_RD) r_tv[a[17:0]] = (old & ~m) | (d & m);
      return old;
    end else if (a[22:18] == 5'b11101) begin
      old = r_gv[a[17:0]];
      if (op != OP_RD) r_gv[a[17:0]] = (old & ~m) | (d & m);
      return old;
    end else if (a[22:19] == 4'b1111) begin
      // the SCSI area (not stored) reads FFFF; the ROMs are stored as dumped, so the X68000 sees each word swapped
      if (a[18:16] == 3'b110) return 16'hFFFF;
      return {r_rom[a[18:0]][7:0], r_rom[a[18:0]][15:8]};
    end
    else return 16'hFFFF;
  endfunction

  task automatic cpu_check(input op_t op, input logic [22:0] a, input logic [15:0] d, input logic [1:0] be,
                           input logic [15:0] msk);
    logic [15:0] q, e;
    e = model_op(op, a, d, be, msk);
    cpu(op, a, d, be, msk, q);
    if (op == OP_RD) begin
      checks++;
      if (q !== e) begin
        errors++;
        if (errors < 20) $display("FAIL CPU read %06x: got %04x expected %04x", a, q, e);
      end
    end
  endtask

  function automatic logic [22:0] rand_addr(input int region);
    case (region)
      0: return {3'b000, 20'($urandom)};
      1: return {5'b11100, 18'($urandom)};
      2: return {5'b11101, 18'($urandom)};
      3: return {4'b1111, 19'($urandom)};
      default: return 23'h100000 + 23'($urandom_range(0, 23'h5FFFFF));
    endcase
  endfunction

  task automatic cpu_random(input int n, input int regions_mask = 5'b11111);
    for (int i = 0; i < n; i++) begin
      int r, k;
      op_t op;
      logic [1:0] be;
      do r = $urandom_range(0, 4); while (!regions_mask[r]);
      k = $urandom_range(0, 9);
      op = (k < 5) ? OP_RD : (k < 8) ? OP_WR : OP_RMW;
      be = 2'($urandom_range(1, 3));
      cpu_check(op, rand_addr(r), 16'($urandom), be, 16'($urandom));
    end
  endtask

  // ---- auxiliary port (system clock): raw SRAM words
  task automatic aux(input logic we, input logic [20:0] a, input logic [15:0] d, output logic [15:0] q);
    @(posedge sysclk);
    aux_addr <= a; aux_wdat <= d; aux_we <= we; aux_req <= 1'b1;
    do @(posedge sysclk); while (!aux_ack);
    q = aux_rdat;
    aux_req <= 1'b0;
    @(posedge sysclk);
  endtask
  // random reads/writes of the spare area (r_spare), and reads of the ROM area through the raw map
  task automatic aux_random(input int n);
    for (int i = 0; i < n; i++) begin
      logic [15:0] q, d;
      int k;
      k = $urandom_range(0, 15);
      d = 16'($urandom);
      if (k < 6) begin
        logic [15:0] off;
        off = 16'($urandom);
        aux(1'b1, 21'h1F0000 + off, d, q);
        r_spare[off] = d;
      end else if (k < 12) begin
        logic [15:0] off;
        off = 16'($urandom);
        aux(1'b0, 21'h1F0000 + off, 0, q);
        checks++;
        if (q !== r_spare[off]) begin errors++; if (errors < 20) $display("FAIL aux read %06h: %04h, expected %04h", 21'h1F0000 + off, q, r_spare[off]); end
      end else begin
        int ri;
        do ri = $urandom_range(0, (1 << 19) - 1); while (rom_sram(ri) < 0);
        aux(1'b0, 21'(rom_sram(ri)), 0, q);
        checks++;
        if (q !== r_rom[ri]) begin errors++; if (errors < 20) $display("FAIL aux ROM read %06h: %04h, expected %04h", rom_sram(ri), q, r_rom[ri]); end
      end
    end
  endtask

  // ---- display ports (video clock)
  // vidcont's per-mode view: the nibbles a port shows
  function automatic logic [15:0] shown(input int p);
    if (memres) return (p % 4 == 0) ? 16'hFFFF : 16'h0000;
    if (gmode[1]) return 16'hFFFF;
    return 16'h000F << (4 * (p % 4));
  endfunction

  // point ports at lines (line = canonical address bits 17-9) and raise rd, wait for the fills, read back and check
  task automatic gv_fill_check(input logic [7:0] ports, input logic [8:0] line [8], input string what);
    int bad = 0;
    @(posedge vclk);
    for (int p = 0; p < 8; p++) if (ports[p]) begin g_addr[p] <= {6'h1D, line[p], 9'd0}; g_rd[p] <= 1'b1; end
    #(40us);
    for (int p = 0; p < 8; p++) if (ports[p]) begin
      for (int o = 0; o <= 512; o++) begin
        @(posedge vclk); #1000;   // after the block RAM models' clock-to-out delay
        if (o > 0) begin
          logic [15:0] e, m;
          m = shown(p);
          e = r_gv[{line[p], 9'(o - 1)}];
          checks++;
          if ((g_rdat[p] & m) !== (e & m)) begin
            if (bad < 5) $display("  %s: port %0d line %03x word %03x: got %04x expected %04x (mask %04x)",
                                  what, p, line[p], o - 1, g_rdat[p], e, m);
            bad++;
          end
        end
        if (o < 512) g_addr[p] <= {6'h1D, line[p], 9'(o)};
      end
    end
    if (bad) begin $display("FAIL %s: %0d words", what, bad); errors += bad; end
    else $display("ok   %s", what);
  endtask

  task automatic tv_fill_check(input logic [1:0] ports, input logic [9:0] blk [2], input string what);
    int bad = 0;
    @(posedge vclk);
    for (int t = 0; t < 2; t++) if (ports[t]) begin t_addr[t] <= {6'h1C, blk[t], 6'd0}; t_rd[t] <= 1'b1; end
    #(20us);
    for (int t = 0; t < 2; t++) if (ports[t]) begin
      for (int o = 0; o <= 64; o++) begin
        @(posedge vclk); #1000;   // after the block RAM models' clock-to-out delay
        if (o > 0)
          for (int pl = 0; pl < 4; pl++) begin
            logic [15:0] e;
            e = r_tv[{blk[t], 6'(o - 1), 2'(pl)}];
            checks++;
            if (t_rdat[t][pl] !== e) begin
              if (bad < 5) $display("  %s: port %0d block %03x group %02x plane %0d: got %04x expected %04x",
                                    what, t, blk[t], o - 1, pl, t_rdat[t][pl], e);
              bad++;
            end
          end
        if (o < 64) t_addr[t] <= {6'h1C, blk[t], 6'(o)};
      end
    end
    if (bad) begin $display("FAIL %s: %0d words", what, bad); errors += bad; end
    else $display("ok   %s", what);
  endtask

  task automatic gv_ports_off();
    @(posedge vclk); g_rd <= '0; t_rd <= '0;
  endtask

  // ---- fast clear: pages in 'pages' clear line 'line' (caddr bits 17-8 = {line, half})
  task automatic fast_clear(input logic [3:0] pages, input logic [8:0] line [4]);
    @(posedge vclk);
    for (int c = 0; c < 4; c++) if (pages[c]) begin c_addr[c] <= {6'h1D, line[c], 1'b0}; c_clear[c] <= 1'b1; end
    #(30us);
    @(posedge vclk); c_clear <= '0;
    for (int c = 0; c < 4; c++) if (pages[c])
      for (int o = 0; o < 512; o++) r_gv[{line[c], 9'(o)}][4*c +: 4] = 4'h0;
  endtask

  // ---- raster copy
  task automatic raster_copy(input logic [10:0] s, input logic [10:0] d, input logic [3:0] planes);
    logic a0;
    a0 = cpy_ack;
    @(posedge sysclk);
    cpy_src <= {6'd0, s}; cpy_dst <= {6'd0, d}; cpy_plane <= planes; cpy_req <= 1'b1;
    fork : wait_ack
      begin wait (cpy_ack != a0); end
      begin #(100us); $display("FAIL raster copy: no ack"); errors++; end
    join_any
    disable wait_ack;
    @(posedge sysclk); cpy_req <= 1'b0;
    for (int g = 0; g < 32; g++)
      for (int pl = 0; pl < 4; pl++)
        if (planes[pl]) r_tv[{d, 5'(g), 2'(pl)}] = r_tv[{s, 5'(g), 2'(pl)}];
  endtask

  // ---- stress: display ports move to new lines every few microseconds while the CPU runs
  logic stress_on = 1'b0;
  initial begin
    wait (stress_on);
    while (stress_on) begin
      @(posedge vclk);
      for (int p = 0; p < 8; p++) begin g_addr[p] <= {6'h1D, 9'($urandom), 9'($urandom)}; g_rd[p] <= $urandom_range(0, 3) != 0; end
      for (int t = 0; t < 2; t++) begin t_addr[t] <= {6'h1C, 10'($urandom), 6'($urandom)}; t_rd[t] <= 1'b1; end
      #($urandom_range(2000, 15000) * 1ns);
    end
  end

  // ---- the run
  logic [8:0] ln [8];
  logic [8:0] cl [4];
  logic [9:0] tb [2];
  initial begin
    for (int i = 0; i < (1 << 20); i++) r_main[i] = 16'($urandom);
    for (int i = 0; i < (1 << 18); i++) begin r_gv[i] = 16'($urandom); r_tv[i] = 16'($urandom); end
    for (int i = 0; i < (1 << 19); i++) r_rom[i] = (i >= 32'h60000 && i < 32'h70000) ? 16'hFFFF : 16'($urandom);
    for (int i = 0; i < (1 << 16); i++) r_spare[i] = 16'($urandom);
    load_all();
    #(200ns);
    @(posedge clk) rst <= 1'b0;
    wait (initdone);
    for (int i = 0; i < (1 << 20); i++) r_main[i] = 16'h0000;     // the power-on clear of main RAM

    // 1 CPU, every region
    cpu_random(3000);
    $display("ok?  CPU random operations, all regions: %0d reads checked, %0d errors so far", checks, errors);
    // a few directed ones: GVRAM byte writes in each byte, read-modify-write with a nibble mask
    cpu_check(OP_WR,  23'h740123, 16'hA5C3, 2'b10, 16'h0);
    cpu_check(OP_WR,  23'h740123, 16'h1234, 2'b01, 16'h0);
    cpu_check(OP_RMW, 23'h740123, 16'hFFFF, 2'b11, 16'h00F0);
    cpu_check(OP_RD,  23'h740123, 16'h0, 2'b11, 16'h0);
    cpu_check(OP_RMW, 23'h700042, 16'h0F0F, 2'b11, 16'h3C3C);
    cpu_check(OP_RD,  23'h700042, 16'h0, 2'b11, 16'h0);
    cpu_check(OP_WR,  23'h7F0000, 16'hDEAD, 2'b11, 16'h0);       // ROM: ignored
    cpu_check(OP_RD,  23'h7F0000, 16'h0, 2'b11, 16'h0);
    cpu_check(OP_RD,  23'h2345AB, 16'h0, 2'b11, 16'h0);          // beyond 2 MB: FFFF
    cpu_check(OP_RD,  23'h7E0012, 16'h0, 2'b11, 16'h0);          // SCSI ROM area: FFFF
    cpu_check(OP_WR,  23'h7E0012, 16'h1234, 2'b11, 16'h0);
    cpu_check(OP_RD,  23'h7DFFFF, 16'h0, 2'b11, 16'h0);          // last CG word
    cpu_check(OP_RD,  23'h7F0000, 16'h0, 2'b11, 16'h0);          // first IPL word
    aux_random(2000);
    $display("ok?  auxiliary port: %0d errors so far", errors);
    compare_all("after CPU operations");

    // 2 GVRAM fills
    gmode = 2'b00; memres = 1'b0;
    ln = '{9'h000, 9'h011, 9'h0A2, 9'h1FF, 9'h100, 9'h011, 9'h033, 9'h044};
    gv_fill_check(8'hFF, ln, "GVRAM fill, 16 colours, 8 ports, 7 lines");
    gv_ports_off();
    gmode = 2'b01;
    ln = '{9'h005, 9'h005, 9'h120, 9'h120, 9'h006, 9'h006, 9'h121, 9'h121};
    gv_fill_check(8'hFF, ln, "GVRAM fill, 256 colours");
    gv_ports_off();
    gmode = 2'b11;
    ln = '{9'h07A, 9'h07A, 9'h07A, 9'h07A, 9'h07B, 9'h07B, 9'h07B, 9'h07B};
    gv_fill_check(8'hFF, ln, "GVRAM fill, 65,536 colours (4 ports, one line)");
    gv_ports_off();
    gmode = 2'b00; memres = 1'b1;
    ln = '{9'h155, 9'h000, 9'h000, 9'h000, 9'h156, 9'h000, 9'h000, 9'h000};
    gv_fill_check(8'h11, ln, "GVRAM fill, 1024 x 1024");
    gv_ports_off();
    memres = 1'b0;
    // a CPU write to a cached line invalidates it: the same line is fetched again
    gmode = 2'b11;
    ln = '{9'h033, 9'h033, 9'h033, 9'h033, 9'h034, 9'h034, 9'h034, 9'h034};
    gv_fill_check(8'h01, ln, "GVRAM fill before a CPU write");
    @(posedge vclk) g_addr[0] <= {6'h1D, 9'h033, 9'd0};
    cpu_check(OP_WR, {5'b11101, 9'h033, 9'h010}, 16'h7E57, 2'b11, 16'h0);
    gv_fill_check(8'h01, ln, "GVRAM refetch after a CPU write");
    gv_ports_off();

    // 3 TVRAM fills
    tb = '{10'h000, 10'h3FF};
    tv_fill_check(2'b11, tb, "TVRAM fill, 2 ports");
    tb = '{10'h155, 10'h155};
    tv_fill_check(2'b11, tb, "TVRAM fill, 2 ports, same block");
    cpu_check(OP_WR, {5'b11100, 10'h155, 6'h05, 2'd2}, 16'hBEEF, 2'b11, 16'h0);
    tv_fill_check(2'b01, tb, "TVRAM refetch after a CPU write");
    gv_ports_off();

    // 4 fast clear
    cl = '{9'h040, 9'h040, 9'h041, 9'h1F0};
    fast_clear(4'hF, cl);
    for (int i = 0; i < 400; i++) cpu_check(OP_RD, {5'b11101, (i < 200) ? 9'h040 : 9'h041, 9'($urandom)}, 0, 2'b11, 0);
    gmode = 2'b00;
    ln = '{9'h040, 9'h040, 9'h041, 9'h1F0, 9'h000, 9'h000, 9'h000, 9'h000};
    gv_fill_check(8'h0F, ln, "fast clear: 3 lines, pages 0+1 merged; fill after");
    gv_ports_off();

    // 5 raster copy
    raster_copy(11'h010, 11'h123, 4'b1011);
    raster_copy(11'h7FF, 11'h000, 4'b0100);
    for (int i = 0; i < 400; i++)
      cpu_check(OP_RD, {5'b11100, (i < 200) ? 11'h123 : 11'h000, 5'($urandom), 2'($urandom)}, 0, 2'b11, 0);
    $display("ok?  raster copy: %0d errors so far", errors);
    compare_all("after fills, clears, copies");

    // 6 stress
    stress_on = 1'b1;
    fork
      cpu_random(20000, 5'b01111);
      aux_random(4000);
    join
    stress_on = 1'b0;
    #(20us);
    gv_ports_off();
    #(1us);
    gmode = 2'b00;
    ln = '{9'h0F0, 9'h0F1, 9'h0F2, 9'h0F3, 9'h1F4, 9'h1F5, 9'h1F6, 9'h1F7};
    gv_fill_check(8'hFF, ln, "GVRAM fill after stress");
    tb = '{10'h2AA, 10'h0BB};
    tv_fill_check(2'b11, tb, "TVRAM fill after stress");

    // 7 the ROMs as dumped: CPU reads from CG and IPL swapped, the SCSI area FFFF, the auxiliary port (the disk
    // controller's firmware) unswapped
    begin
      int e0;
      e0 = errors;
      cpu_check(OP_RD, 23'h7F0000, 16'h0, 2'b11, 16'h0);          // the IPL's reset vector
      cpu_check(OP_RD, 23'h7F0002, 16'h0, 2'b11, 16'h0);
      cpu_check(OP_RD, 23'h780000, 16'h0, 2'b11, 16'h0);          // CG's first word
      cpu_check(OP_RD, 23'h79D400, 16'h0, 2'b11, 16'h0);          // CG's 8 x 16 font (F3A800)
      cpu_check(OP_RD, 23'h7E1234, 16'h0, 2'b11, 16'h0);          // SCSI area: FFFF
      cpu_random(4000);
      aux_random(500);
      $display("%s  ROM reads swapped, aux unswapped: %0d errors", (errors == e0) ? "ok " : "FAIL", errors - e0);
    end

    // 8
    compare_all("final");
    if (u_ram.violations) begin $display("FAIL SRAM timing violations: %0d", u_ram.violations); errors++; end
    $display("%s: %0d checks, %0d errors", errors ? "FAILED" : "PASSED", checks, errors);
    $finish;
  end

  initial begin #(400ms); $display("FAIL timeout"); $finish; end
endmodule
