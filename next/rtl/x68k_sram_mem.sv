// X68000 on the ZX Spectrum Next KS3: the memory subsystem on the 4 MB SRAM.
// Replaces the MiSTer core's memcont (SDRAM + caches), gvram_ctrl (half of GVRAM in block RAM) and tvram_ddr (TVRAM
// in DDR3) with one SRAM: docs/x68000-next-memory-subsystem.md.
//
// SRAM map, word addresses (the firmware's 16 KB pages in brackets):
//   000000-0FFFFF  main RAM, 2 MB (X68000 000000-1FFFFF)                     [0-127]
//   100000-13FFFF  GVRAM, bank-packed: bank b at 100000 + b * 10000           [128-159]
//   140000-17FFFF  TVRAM, as the core addresses it (4 planes interleaved word by word) [160-191]
//   180000-1DFFFF  CG ROM (X68000 F00000-FBFFFF)                              [192-239]
//   1E0000-1EFFFF  IPL ROM (X68000 FE0000-FFFFFF)                             [240-247]
//   1F0000-1FFFFF  spare: the firmware's config block and selected file names  [248-255]
// The SCSI ROM area between (X68000 FC0000-FDFFFF) is not stored and reads FFFF, so the IPL finds no SCSI ROM
// there (the core's SxSI driver is in block RAM). Each SRAM word holds the 68000's even byte in D15-D8. The KS3
// firmware loads files little-endian (core.cfg resource=), so the ROM files on the card are byte-swapped.
//
// GVRAM bank-packing. The core addresses GVRAM as canonical 16-bit words w, nibble n belonging to page n. The SRAM
// holds page n's nibbles 4 to a word: canonical (w, n) <-> bank n, word w >> 2, nibble w & 3. A display line of 4
// independently scrolled 16-colour pages is then 4 x 128 reads rather than 4 x 512. Every access is translated, so all
// modes behave exactly as with canonical storage.
//
// The interfaces are the MiSTer core's, so X68mmapCV, vidcont, rastercopy and the clear sequencer stay as they are:
//   CPU/DMA bus (X68mmapCV's ram_*): word reads, byte writes, masked read-modify-writes (new = old & ~mask |
//     data & mask, on the bytes in b_rmw). b_ack = done && still requested; done clears when the request drops.
//     The bus runs on the system clock (clk / 2 from the same MMCM) and is sampled directly. Main RAM beyond 2 MB
//     and the SCSI ROM area read FFFF and ignore writes; ROM ignores writes.
//   GVRAM display ports g00-g03, g10-g13 (vidcont's two ping-pong sets of four page ports): a port with rd high and
//     an address whose 512-word line (canonical address bits 17-9) is not what its cache holds gets the line
//     fetched (vidcont asks a line ahead and does not wait). Cache reads are registered on vclk (1 clock). The banks
//     fetched depend on the mode (gv_banks); ports asking for the same line share one fetch, which is how the four
//     ports of 65,536-colour mode (four quarters of one line) cost one line. CPU writes to a cached line and fast
//     clears invalidate it (as gvram_ctrl).
//   TVRAM display ports t0, t1: 64-group blocks (a group is one word of each of the 4 planes), fetched the same way;
//     CPU writes and raster copies into a cached block invalidate it (as tvram_ddr).
//   Fast clear g0-g3_caddr/_clear: when a page's clear address (bits 23-8) changes, that page's part of the 512-word
//     line is zeroed (pages asking for the same line at once together), as gvram_ctrl does.
//   Raster copy (rastercopy): 32 groups from block src to block dst, the planes in cpy_plane; cpy_ack toggles.
//
// One SRAM access per 2-clock slot. Work is done in chunks (a CPU access; a fill, clear or copy group of 1-8
// accesses); when the CPU and other work both wait they take turns chunk for chunk, so the CPU waits at most one
// chunk and the display gets at least half the slots. Among the rest: GVRAM fill, TVRAM fill, clear, copy.
module x68k_sram_mem (
  input  logic        clk,          // memory clock, 80 MHz
  input  logic        rst,
  input  logic        vclk,         // video clock (cache read side)
  input  logic        sclk,         // system clock: clk / 2 from the same MMCM, edges aligned (the CPU bus side)

  // CPU / DMA bus
  input  logic [22:0] b_addr,
  input  logic [15:0] b_wdat,
  output logic [15:0] b_rdat,
  input  logic        b_rd,
  input  logic [1:0]  b_wr,
  input  logic [1:0]  b_rmw,
  input  logic [15:0] b_rmwmsk,
  output logic        b_ack,

  // GVRAM display ports (vidcont): set 0 = g00-g03, set 1 = g10-g13
  input  logic [23:0] g00_addr, g01_addr, g02_addr, g03_addr, g10_addr, g11_addr, g12_addr, g13_addr,
  input  logic        g00_rd,   g01_rd,   g02_rd,   g03_rd,   g10_rd,   g11_rd,   g12_rd,   g13_rd,
  output logic [15:0] g00_rdat, g01_rdat, g02_rdat, g03_rdat, g10_rdat, g11_rdat, g12_rdat, g13_rdat,
  input  logic [1:0]  gmode,        // 00 16 colours, 01 256, 1x 65,536
  input  logic        memres,       // 1024 x 1024

  // TVRAM display ports
  input  logic [21:0] t0_addr, t1_addr,
  input  logic        t0_rd, t1_rd,
  output logic [15:0] t0_rdat0, t0_rdat1, t0_rdat2, t0_rdat3, t1_rdat0, t1_rdat1, t1_rdat2, t1_rdat3,

  // fast clear
  input  logic [23:8] g0_caddr, g1_caddr, g2_caddr, g3_caddr,
  input  logic        g0_clear, g1_clear, g2_clear, g3_clear,

  // raster copy
  input  logic [16:0] cpy_src, cpy_dst,      // block numbers (bits 10-0 used)
  input  logic [3:0]  cpy_plane,
  input  logic        cpy_req,
  output logic        cpy_ack,

  // auxiliary port (the disk controller, x68k_disk): one SRAM word at a raw SRAM address, at low priority, on the
  // system clock like the CPU bus. aux_ack = done && still requested, as b_ack.
  input  logic [20:0] aux_addr,
  input  logic [15:0] aux_wdat,
  input  logic        aux_req,
  input  logic        aux_we,
  output logic [15:0] aux_rdat,
  output logic        aux_ack,

  output logic        initdone,
  output logic [15:0] dbg,          // debug: the sequencer's state (see the assign below)

  output wire  [20:0] ram_addr_o,
  inout  wire  [15:0] ram_data_io,
  output wire         ram_cs_n_o,
  output wire         ram_oe_n_o,
  output wire         ram_we_n_o,
  output wire         ram_ub_n_o,
  output wire         ram_lb_n_o
);
  // ------------------------------------------------------------------------------------------------ PHY
  logic        op_valid, op_ready, op_we;
  logic [20:0] op_addr;
  logic [15:0] op_wdata;
  logic [1:0]  op_be;
  logic        rsp_valid;
  logic [15:0] rsp_data;
  x68k_sram_phy u_phy (.clk, .rst, .op_valid, .op_ready, .op_we, .op_addr, .op_wdata, .op_be, .rsp_valid,
                       .rsp_data, .ram_addr_o, .ram_data_io, .ram_cs_n_o, .ram_oe_n_o, .ram_we_n_o, .ram_ub_n_o,
                       .ram_lb_n_o);

  // ------------------------------------------------------------------------------------------------ helpers
  function automatic logic [20:0] gv_word(input logic [1:0] bank, input logic [15:0] packed_index);
    gv_word = {1'b1, 2'b00, bank, packed_index};                  // 100000 + bank * 10000 + index
  endfunction
  function automatic logic [20:0] tv_word(input logic [17:0] tv_index);   // index as the core addresses TVRAM
    tv_word = {3'b101, tv_index};                                 // 140000 + index
  endfunction
  // the first set bit of m at or after position 'from', cyclically ('from' if none)
  function automatic logic [1:0] next_bit(input logic [3:0] m, input logic [1:0] from);
    logic [1:0] r;
    r = from;
    for (int i = 3; i >= 0; i--) if (m[from + 2'(i)]) r = from + 2'(i);
    next_bit = r;
  endfunction
  // Banks (pages) a display port needs. vidcont: 16 and 256 colours, port p shows nibble p (256 colours pairs
  // ports 0+1 and 2+3); 65,536 colours, every port shows whole words; 1024 x 1024, port 0 only, whole words.
  function automatic logic [3:0] gv_banks(input logic [1:0] page, input logic [1:0] gm, input logic res1024);
    if (res1024)     gv_banks = (page == 2'd0) ? 4'hF : 4'h0;
    else if (gm[1])  gv_banks = 4'hF;
    else             gv_banks = 4'b0001 << page;
  endfunction

  // ------------------------------------------------------------------------------------------------ inputs
  // Display requests come from the video clock: rd is synchronised, and an address counts once it has been the
  // same for two clocks (vidcont sets them a line ahead).
  logic [23:0] ga_q [8], ga_qq [8];
  logic [7:0]  grd_s1, grd_s2;
  logic [21:0] ta_q [2], ta_qq [2];
  logic [1:0]  trd_s1, trd_s2;
  always_ff @(posedge clk) begin
    ga_q[0] <= g00_addr; ga_q[1] <= g01_addr; ga_q[2] <= g02_addr; ga_q[3] <= g03_addr;
    ga_q[4] <= g10_addr; ga_q[5] <= g11_addr; ga_q[6] <= g12_addr; ga_q[7] <= g13_addr;
    for (int p = 0; p < 8; p++) ga_qq[p] <= ga_q[p];
    grd_s1 <= {g13_rd, g12_rd, g11_rd, g10_rd, g03_rd, g02_rd, g01_rd, g00_rd};
    grd_s2 <= grd_s1;
    ta_q[0] <= t0_addr; ta_q[1] <= t1_addr;
    ta_qq[0] <= ta_q[0]; ta_qq[1] <= ta_q[1];
    trd_s1 <= {t1_rd, t0_rd}; trd_s2 <= trd_s1;
  end

  // ------------------------------------------------------------------------------------------------ caches
  // GVRAM: per port 512 x 16 canonical words, written 2 at a time on clk, read 1 at a time on vclk.
  logic [7:0]  gc_we;
  logic [7:0]  gc_waddr;
  logic [31:0] gc_wdata;
  logic [15:0] gc_q [8];
  wire  [8:0]  gc_raddr [8] = '{g00_addr[8:0], g01_addr[8:0], g02_addr[8:0], g03_addr[8:0],
                                g10_addr[8:0], g11_addr[8:0], g12_addr[8:0], g13_addr[8:0]};
  generate
    for (genvar p = 0; p < 8; p++) begin : g_gc
      x68k_line_cache u_c (.wclk(clk), .we(gc_we[p]), .waddr(gc_waddr), .wdata(gc_wdata),
                           .rclk(vclk), .raddr(gc_raddr[p]), .q(gc_q[p]));
    end
  endgenerate
  assign g00_rdat = gc_q[0]; assign g01_rdat = gc_q[1]; assign g02_rdat = gc_q[2]; assign g03_rdat = gc_q[3];
  assign g10_rdat = gc_q[4]; assign g11_rdat = gc_q[5]; assign g12_rdat = gc_q[6]; assign g13_rdat = gc_q[7];

  // TVRAM: per port 64 groups x 4 planes, one 64 x 64 block RAM written a plane (2 byte lanes) at a time on clk,
  // read a group at a time, registered, on vclk.
  logic [1:0]  tc_we;
  logic [1:0]  tc_plane;
  logic [5:0]  tc_waddr;
  logic [15:0] tc_wdata;
  logic [63:0] tc_q [2];
  generate
    for (genvar t = 0; t < 2; t++) begin : g_tc
      logic [63:0] m [64];
      always_ff @(posedge clk)
        for (int i = 0; i < 8; i++)
          if (tc_we[t] && tc_plane == 2'(i / 2)) m[tc_waddr][8*i +: 8] <= tc_wdata[8*(i % 2) +: 8];
      always_ff @(posedge vclk) tc_q[t] <= m[(t == 0) ? t0_addr[5:0] : t1_addr[5:0]];
    end
  endgenerate
  assign {t0_rdat3, t0_rdat2, t0_rdat1, t0_rdat0} = tc_q[0];
  assign {t1_rdat3, t1_rdat2, t1_rdat1, t1_rdat0} = tc_q[1];

  // ------------------------------------------------------------------------------------------------ tags, needs
  logic [8:0] g_tag [8];
  logic [7:0] g_valid;
  logic [9:0] t_tag [2];
  logic [1:0] t_valid;
  logic [9:0] c_tag [4];            // fast clear: last clear address (bits 17-8) per page
  logic [3:0] c_valid;

  logic [3:0] g_banks [8];
  logic [7:0] g_need;
  always_comb
    for (int p = 0; p < 8; p++) begin
      g_banks[p] = gv_banks(2'(p % 4), gmode, memres);
      g_need[p]  = grd_s2[p] && (ga_q[p] == ga_qq[p]) && (g_banks[p] != 4'h0) &&
                   (!g_valid[p] || g_tag[p] != ga_q[p][17:9]);
    end
  logic [1:0] t_need;
  always_comb
    for (int t = 0; t < 2; t++)
      t_need[t] = trd_s2[t] && (ta_q[t] == ta_qq[t]) && (!t_valid[t] || t_tag[t] != ta_q[t][15:6]);
  wire [23:8] c_addr [4] = '{g0_caddr, g1_caddr, g2_caddr, g3_caddr};
  wire [3:0]  c_req = {g3_clear, g2_clear, g1_clear, g0_clear};
  logic [3:0] c_need;
  always_comb
    for (int c = 0; c < 4; c++) c_need[c] = c_req[c] && (!c_valid[c] || c_tag[c] != c_addr[c][17:8]);

  // ------------------------------------------------------------------------------------------------ CPU decode
  // The bus comes from the system clock and changes only at its edges; it is timed as two memory clocks (multicycle,
  // next/vivado/x68k_timing.xdc), so it is captured only on the memory-clock edges that coincide with a system-clock
  // edge. s_tog toggles every system clock; its copy here changes after the edges in between, so s_t1 != s_t2 marks
  // the aligned edges.
  logic s_tog = 1'b0;
  always_ff @(posedge sclk) s_tog <= !s_tog;
  logic        s_t1 = 1'b0, s_t2 = 1'b0;
  logic [22:0] bq_addr;
  logic [15:0] bq_wdat, bq_rmwmsk;
  logic        bq_rd = 1'b0;
  logic [20:0] aq_addr;
  logic [15:0] aq_wdat;
  logic        aq_req = 1'b0, aq_we = 1'b0;
  logic [1:0]  bq_wr = '0, bq_rmw = '0;
  always_ff @(posedge clk) begin
    s_t1 <= s_tog; s_t2 <= s_t1;
    if (s_t1 != s_t2) begin
      bq_addr <= b_addr; bq_wdat <= b_wdat; bq_rmwmsk <= b_rmwmsk; bq_rd <= b_rd; bq_wr <= b_wr; bq_rmw <= b_rmw;
      aq_addr <= aux_addr; aq_wdat <= aux_wdat; aq_req <= aux_req; aq_we <= aux_we;
    end
  end
  wire        cpu_req  = bq_rd || (|bq_wr) || (|bq_rmw);
  wire        cpu_req_now = b_rd || (|b_wr) || (|b_rmw);   // for the acknowledge: as the bus requests it now
  wire        cpu_rmw  = |bq_rmw;
  wire        cpu_wr   = !cpu_rmw && (|bq_wr);
  wire        cpu_rd   = !cpu_rmw && !cpu_wr;
  wire [22:0] ra       = bq_addr;
  wire        is_main  = (ra[22:20] == 3'b000);              // 000000-0FFFFF
  wire        is_tv    = (ra[22:18] == 5'b11100);            // 700000-73FFFF
  wire        is_gv    = (ra[22:18] == 5'b11101);            // 740000-77FFFF
  wire        is_ipl   = (ra[22:16] == 7'h7F);               // 7F0000-7FFFFF
  wire        is_rom   = (ra[22:19] == 4'b1111) && (ra[18:16] != 3'b110);   // CG 780000-7DFFFF, IPL
  wire [20:0] word_addr = is_main ? {1'b0, ra[19:0]} : is_tv ? tv_word(ra[17:0]) :
                          is_ipl ? {5'b11110, ra[15:0]} : {2'b11, ra[18:0]};
  wire [15:0] cpu_mask = cpu_rmw ? (bq_rmwmsk & {{8{bq_rmw[1]}}, {8{bq_rmw[0]}}}) : {{8{bq_wr[1]}}, {8{bq_wr[0]}}};
  wire [3:0]  cpu_nib  = {|cpu_mask[15:12], |cpu_mask[11:8], |cpu_mask[7:4], |cpu_mask[3:0]};

  // ------------------------------------------------------------------------------------------------ read metadata
  // One entry per read issued, in order; the response handler routes each read's data by it.
  localparam logic [2:0] M_CPU = 3'd0, M_CPUGV = 3'd1, M_RMW = 3'd2, M_GVF = 3'd3, M_TVF = 3'd4, M_CPY = 3'd5,
                         M_AUX = 3'd6;
  localparam int MW = 3 + 2 + 1 + 7 + 8;
  logic [MW-1:0] mq [4];
  logic [1:0]    mq_wp, mq_rp;
  wire           mq_empty = (mq_wp == mq_rp);
  logic [2:0]    om_kind;           // metadata of the read being presented
  logic [1:0]    om_bank;           // bank (GVRAM) or plane (TVRAM)
  logic          om_last;           // GVRAM fill: the group's last bank
  logic [6:0]    om_k;              // GVRAM fill: packed index in the line; TVRAM fill: group; copy: plane
  logic [7:0]    om_dest;           // GVRAM fill: caches to write; TVRAM fill: bit t = cache t
  wire  [MW-1:0] head = mq[mq_rp];
  wire  [2:0]    h_kind = head[MW-1 -: 3];
  wire  [1:0]    h_bank = head[17:16];
  wire           h_last = head[15];
  wire  [6:0]    h_k    = head[14:8];
  wire  [7:0]    h_dest = head[7:0];

  // ------------------------------------------------------------------------------------------------ state
  typedef enum logic [4:0] {S_IDLE, S_AUX_WAIT, S_AUX_DONE, S_CPU_RD, S_CPU_GVRD, S_CPU_WAIT, S_CPU_RMWR, S_CPU_RMWW, S_CPU_GV_RMWR,
                            S_CPU_GV_RMWW, S_CPU_DONE, S_GVF, S_TVF, S_CLR, S_CPY_RD, S_CPY_WAIT, S_CPY_WR}
                            state_t;
  state_t st;
  logic   cpu_turn;                 // the CPU had the last chunk
  logic   cpu_done;
  assign  b_ack = cpu_done && cpu_req_now;
  logic   aux_done;
  assign  aux_ack = aux_done && aux_req;

  logic [3:0]  cpu_left;            // GVRAM: banks still to do
  logic [1:0]  cpu_b;               // GVRAM read-modify-write: bank being done
  logic        cpu_gv;              // the read being waited for is a GVRAM read (assembled in cpu_acc)
  logic [15:0] cpu_acc;             // GVRAM read: canonical word being assembled
  logic [15:0] rmw_old;

  // invalidations requested this clock (applied next clock, before any fill starting then sets a tag)
  logic       tinv, ginv;
  logic [9:0] tinv_tag;
  logic [8:0] ginv_tag;

  // GVRAM fill job
  logic        gvf_busy;
  logic [8:0]  gvf_line;
  logic [3:0]  gvf_banks;
  logic [7:0]  gvf_dest;
  logic [6:0]  gvf_k;
  logic [1:0]  gvf_b;
  logic [15:0] gv_grp [4];          // the group's 4 canonical words being assembled
  logic        gv_wr_pend, gv_wr_half;
  logic [6:0]  gv_wr_k;
  logic [7:0]  gv_wr_dest;
  logic [15:0] gv_wr_data [4];

  // TVRAM fill job
  logic       tvf_busy;
  logic [9:0] tvf_block;
  logic [1:0] tvf_dest;
  logic [5:0] tvf_g;
  logic [1:0] tvf_p;

  // clear job
  logic       clr_busy;
  logic [8:0] clr_line;
  logic [3:0] clr_planes;
  logic [6:0] clr_k;
  logic [1:0] clr_p;

  // copy job
  logic        cpy_seen, cpy_pend, cpy_busy;
  logic [10:0] cpy_s, cpy_d;
  logic [3:0]  cpy_pl, cpy_left;
  logic [4:0]  cpy_g;
  logic [15:0] cpy_buf [4];

  assign dbg = {5'(st), cpy_busy, cpy_pend, gvf_busy, tvf_busy, clr_busy, aq_req, cpu_req, cpu_done,
                op_valid, mq_empty, cpy_ack};
  wire taken     = op_valid && op_ready;
  wire may_issue = !op_valid || taken;      // the sequencer may present a new op this clock
  wire others    = gvf_busy || tvf_busy || clr_busy || cpy_busy;

`define ISSUE(WE, A, D, BE) begin op_valid <= 1'b1; op_we <= (WE); op_addr <= (A); op_wdata <= (D); op_be <= (BE); end
`define META(KIND, BANK, LAST, K, DEST) begin om_kind <= (KIND); om_bank <= (BANK); om_last <= (LAST); om_k <= (K); om_dest <= (DEST); end

  // After a power-on reset (rst: the FPGA configured, or the clocks relocked) main RAM is cleared, as a power cycle
  // clears a real X68000's DRAM: the Next's SRAM keeps its contents while powered, so a reloaded core would otherwise
  // find the last session's memory (the IPL then RAM-boots a stale Human68k). 1M words, one per slot: 26 ms.
  // initdone (the core's ram_inidone) rises when it's done; nothing else is served before.
  logic [20:0] init_a;

  always_ff @(posedge clk) begin
    gc_we <= '0;
    tc_we <= '0;
    tinv  <= 1'b0;
    ginv  <= 1'b0;
    if (rst) begin
      st <= S_IDLE; op_valid <= 1'b0; op_we <= 1'b0; cpu_done <= 1'b0; cpu_turn <= 1'b0; aux_done <= 1'b0;
      g_valid <= '0; t_valid <= '0; c_valid <= '0;
      gvf_busy <= 1'b0; tvf_busy <= 1'b0; clr_busy <= 1'b0; cpy_busy <= 1'b0; cpy_pend <= 1'b0; cpy_seen <= 1'b0;
      cpy_ack <= 1'b0; mq_wp <= '0; mq_rp <= '0; gv_wr_pend <= 1'b0; gv_wr_half <= 1'b0;
      for (int j = 0; j < 4; j++) gv_grp[j] <= '0;
      init_a <= '0; initdone <= 1'b0;
    end else begin
      if (!cpu_req) cpu_done <= 1'b0;
      if (!aq_req)  aux_done <= 1'b0;

      // raster copy requests: a level, taken once per rising edge (as tvram_ddr)
      if (!cpy_req) cpy_seen <= 1'b0;
      else if (!cpy_seen) begin
        cpy_seen <= 1'b1; cpy_pend <= 1'b1;
        cpy_s <= cpy_src[10:0]; cpy_d <= cpy_dst[10:0]; cpy_pl <= cpy_plane;
      end

      // invalidations (before job starts below, which win)
      if (tinv) for (int t = 0; t < 2; t++) if (t_tag[t] == tinv_tag) t_valid[t] <= 1'b0;
      if (ginv) for (int q = 0; q < 8; q++) if (g_tag[q] == ginv_tag) g_valid[q] <= 1'b0;

      // a GVRAM group's 4 canonical words go into the caches 2 at a time (before the response handler, whose
      // next group, arriving as this one's second half is written, must win gv_wr_pend)
      if (gv_wr_pend) begin
        gc_we    <= gv_wr_dest;
        gc_waddr <= {gv_wr_k, gv_wr_half};
        gc_wdata <= gv_wr_half ? {gv_wr_data[3], gv_wr_data[2]} : {gv_wr_data[1], gv_wr_data[0]};
        gv_wr_half <= !gv_wr_half;
        if (gv_wr_half) gv_wr_pend <= 1'b0;
      end

      // ---- read responses
      if (rsp_valid) begin
        mq_rp <= mq_rp + 2'd1;
        case (h_kind)
          // the ROMs are loaded as dumped, and the Next's loader puts file byte 2n in a word's low half: the X68000's
          // reads from the CG and IPL areas get the bytes swapped back
          M_CPU:   b_rdat <= is_rom ? {rsp_data[7:0], rsp_data[15:8]} : rsp_data;
          M_CPUGV: cpu_acc[4*h_bank +: 4] <= rsp_data[4*h_k[1:0] +: 4];
          M_RMW:   rmw_old <= rsp_data;
          M_GVF: begin
            // nibble 'bank' of the group's canonical word j is nibble j of the bank's packed word
            if (!h_last)
              for (int j = 0; j < 4; j++) gv_grp[j][4*h_bank +: 4] <= rsp_data[4*j +: 4];
            else begin
              for (int j = 0; j < 4; j++) begin
                logic [15:0] w;
                w = gv_grp[j];
                w[4*h_bank +: 4] = rsp_data[4*j +: 4];
                gv_wr_data[j] <= w;
                gv_grp[j] <= '0;
              end
              gv_wr_pend <= 1'b1; gv_wr_half <= 1'b0; gv_wr_k <= h_k; gv_wr_dest <= h_dest;
            end
          end
          M_TVF: begin
            tc_we <= h_dest[1:0]; tc_plane <= h_bank; tc_waddr <= h_k[5:0]; tc_wdata <= rsp_data;
          end
          M_AUX:   aux_rdat <= rsp_data;
          default: cpy_buf[h_k[1:0]] <= rsp_data;   // M_CPY
        endcase
      end

      // ---- a read taken: its metadata into the queue
      if (taken) begin
        op_valid <= 1'b0;
        if (!op_we) begin
          mq[mq_wp] <= {om_kind, om_bank, om_last, om_k, om_dest};
          mq_wp <= mq_wp + 2'd1;
        end
      end

      // ---- sequencer
      if (may_issue) begin
        case (st)
          S_IDLE: if (!initdone) begin
            if (init_a == 21'h100000) initdone <= 1'b1;
            else begin `ISSUE(1'b1, init_a, 16'h0000, 2'b11) init_a <= init_a + 21'd1; end
          end else begin
            // start new jobs
            if (!gvf_busy && (|g_need)) begin
              // the lowest port in need, with every port needing the same line; the union of their banks
              logic [2:0] p0;
              logic [8:0] line;
              logic [7:0] dest;
              logic [3:0] banks;
              p0 = 3'd0;
              for (int p = 7; p >= 0; p--) if (g_need[p]) p0 = 3'(p);
              line = ga_q[p0][17:9];
              dest = '0; banks = '0;
              for (int q = 0; q < 8; q++)
                if (g_need[q] && ga_q[q][17:9] == line) begin
                  dest[q] = 1'b1; banks = banks | g_banks[q];
                  g_tag[q] <= line; g_valid[q] <= 1'b1;
                end
              gvf_busy <= 1'b1; gvf_line <= line; gvf_banks <= banks; gvf_dest <= dest;
              gvf_k <= '0; gvf_b <= next_bit(banks, 2'd0);
            end
            if (!tvf_busy && (|t_need)) begin
              logic       t0;
              logic [9:0] blk;
              t0  = !t_need[0];
              blk = ta_q[t0][15:6];
              for (int t = 0; t < 2; t++)
                if (t_need[t] && ta_q[t][15:6] == blk) begin
                  tvf_dest[t] <= 1'b1; t_tag[t] <= blk; t_valid[t] <= 1'b1;
                end else tvf_dest[t] <= 1'b0;
              tvf_busy <= 1'b1; tvf_block <= blk; tvf_g <= '0; tvf_p <= '0;
            end
            if (!clr_busy && (|c_need)) begin
              logic [1:0] c0;
              logic [8:0] line;
              logic [3:0] planes;
              c0 = 2'd0;
              for (int c = 3; c >= 0; c--) if (c_need[c]) c0 = 2'(c);
              line = c_addr[c0][17:9];
              planes = '0;
              for (int c = 0; c < 4; c++)
                if (c_need[c] && c_addr[c][17:9] == line) begin
                  planes[c] = 1'b1; c_tag[c] <= c_addr[c][17:8]; c_valid[c] <= 1'b1;
                end
              clr_busy <= 1'b1; clr_line <= line; clr_planes <= planes; clr_k <= '0;
              clr_p <= next_bit(planes, 2'd0);
            end
            if (!cpy_busy && cpy_pend) begin
              cpy_pend <= 1'b0; cpy_busy <= 1'b1; cpy_g <= '0;
            end

            // the next chunk
            if (cpu_req && !cpu_done && !(cpu_turn && others)) begin
              cpu_turn <= 1'b1;
              if (is_gv) begin
                cpu_left <= cpu_rd ? 4'hF : cpu_nib;
                cpu_acc  <= '0;
                st <= cpu_rd ? S_CPU_GVRD : S_CPU_GV_RMWR;
              end else if (!is_main && !is_tv && !is_rom) begin
                b_rdat <= 16'hFFFF; st <= S_CPU_DONE;     // beyond 2 MB, SCSI ROM area
              end else if (cpu_rd) begin
                st <= S_CPU_RD;
              end else if (is_rom) begin
                st <= S_CPU_DONE;                          // ROM: writes ignored
              end else if (cpu_rmw) begin
                st <= S_CPU_RMWR;
              end else begin
                `ISSUE(1'b1, word_addr, bq_wdat, bq_wr)
                if (is_tv) begin tinv <= 1'b1; tinv_tag <= ra[17:8]; end
                st <= S_CPU_DONE;
              end
            end else begin
              cpu_turn <= 1'b0;
              if (aq_req && !aux_done) begin              // the auxiliary port: before the display and other work
                if (aq_we) begin
                  `ISSUE(1'b1, aq_addr, aq_wdat, 2'b11)
                  st <= S_AUX_DONE;
                end else begin
                  `ISSUE(1'b0, aq_addr, 16'h0000, 2'b11)
                  `META(M_AUX, 2'd0, 1'b0, 7'd0, 8'd0)
                  st <= S_AUX_WAIT;
                end
              end
              else if (gvf_busy) st <= S_GVF;
              else if (tvf_busy) st <= S_TVF;
              else if (clr_busy) st <= S_CLR;
              else if (cpy_busy) begin cpy_left <= cpy_pl; st <= S_CPY_RD; end
            end
          end

          // ---- CPU: word read (main RAM, TVRAM, ROM)
          S_CPU_RD: begin
            `ISSUE(1'b0, word_addr, 16'h0000, 2'b11)
            `META(M_CPU, 2'd0, 1'b0, 7'd0, 8'd0)
            cpu_gv <= 1'b0;
            st <= S_CPU_WAIT;
          end

          // ---- CPU: GVRAM read, one read per bank; the response handler assembles the canonical word
          S_CPU_GVRD: begin
            logic [1:0] b;
            b = next_bit(cpu_left, 2'd0);
            `ISSUE(1'b0, gv_word(b, ra[17:2]), 16'h0000, 2'b11)
            `META(M_CPUGV, b, 1'b0, {5'd0, ra[1:0]}, 8'd0)
            cpu_left[b] <= 1'b0;
            cpu_gv <= 1'b1;
            if (cpu_left == (4'b0001 << b)) st <= S_CPU_WAIT;
          end
          S_CPU_WAIT: if (!op_valid && mq_empty) begin
            if (cpu_gv) b_rdat <= cpu_acc;
            st <= S_CPU_DONE;
          end

          // ---- CPU: masked read-modify-write of a word (main RAM, TVRAM)
          S_CPU_RMWR: begin
            `ISSUE(1'b0, word_addr, 16'h0000, 2'b11)
            `META(M_RMW, 2'd0, 1'b0, 7'd0, 8'd0)
            st <= S_CPU_RMWW;
          end
          S_CPU_RMWW: if (!op_valid && mq_empty) begin
            `ISSUE(1'b1, word_addr, (rmw_old & ~cpu_mask) | (bq_wdat & cpu_mask), bq_rmw)
            if (is_tv) begin tinv <= 1'b1; tinv_tag <= ra[17:8]; end
            st <= S_CPU_DONE;
          end

          // ---- CPU: GVRAM write / read-modify-write: each bank whose nibble changes is read and written back
          S_CPU_GV_RMWR: begin
            if (cpu_left == 4'h0) begin
              ginv <= 1'b1; ginv_tag <= ra[17:9];
              st <= S_CPU_DONE;
            end else begin
              logic [1:0] b;
              b = next_bit(cpu_left, 2'd0);
              cpu_b <= b;
              `ISSUE(1'b0, gv_word(b, ra[17:2]), 16'h0000, 2'b11)
              `META(M_RMW, 2'd0, 1'b0, 7'd0, 8'd0)
              st <= S_CPU_GV_RMWW;
            end
          end
          S_CPU_GV_RMWW: if (!op_valid && mq_empty) begin
            logic [3:0]  m, n;
            logic [15:0] w;
            m = cpu_mask[4*cpu_b +: 4];
            n = (rmw_old[4*ra[1:0] +: 4] & ~m) | (bq_wdat[4*cpu_b +: 4] & m);
            w = rmw_old;
            w[4*ra[1:0] +: 4] = n;
            `ISSUE(1'b1, gv_word(cpu_b, ra[17:2]), w, 2'b11)
            cpu_left[cpu_b] <= 1'b0;
            st <= S_CPU_GV_RMWR;
          end

          S_CPU_DONE: begin cpu_done <= 1'b1; st <= S_IDLE; end

          // ---- auxiliary port
          S_AUX_WAIT: if (!op_valid && mq_empty) st <= S_AUX_DONE;
          S_AUX_DONE: begin aux_done <= 1'b1; st <= S_IDLE; end

          // ---- GVRAM fill: one group (the banks' words at one packed index) per chunk
          S_GVF: begin
            logic [1:0] nb;
            logic       lastb;
            nb    = next_bit(gvf_banks, gvf_b + 2'd1);
            lastb = (nb <= gvf_b);                       // wrapped round: the group's last bank
            `ISSUE(1'b0, gv_word(gvf_b, {gvf_line, gvf_k}), 16'h0000, 2'b11)
            `META(M_GVF, gvf_b, lastb, gvf_k, gvf_dest)
            gvf_b <= nb;
            if (lastb) begin
              gvf_k <= gvf_k + 7'd1;
              if (gvf_k == 7'd127) gvf_busy <= 1'b0;
              st <= S_IDLE;
            end
          end

          // ---- TVRAM fill: one group (4 planes) per chunk
          S_TVF: begin
            `ISSUE(1'b0, tv_word({tvf_block, tvf_g, tvf_p}), 16'h0000, 2'b11)
            `META(M_TVF, tvf_p, 1'b0, {1'b0, tvf_g}, {6'd0, tvf_dest})
            tvf_p <= tvf_p + 2'd1;
            if (tvf_p == 2'd3) begin
              tvf_g <= tvf_g + 6'd1;
              if (tvf_g == 6'd63) tvf_busy <= 1'b0;
              st <= S_IDLE;
            end
          end

          // ---- fast clear: zero the cleared pages' packed words, one packed index per chunk
          S_CLR: begin
            logic [1:0] np;
            np = next_bit(clr_planes, clr_p + 2'd1);
            `ISSUE(1'b1, gv_word(clr_p, {clr_line, clr_k}), 16'h0000, 2'b11)
            clr_p <= np;
            if (np <= clr_p) begin
              clr_k <= clr_k + 7'd1;
              if (clr_k == 7'd127) begin
                clr_busy <= 1'b0;
                ginv <= 1'b1; ginv_tag <= clr_line;
              end
              st <= S_IDLE;
            end
          end

          // ---- raster copy: read one group's chosen planes, then write them; one group per chunk
          S_CPY_RD: begin
            if (cpy_left == 4'h0) begin                 // no planes chosen
              cpy_busy <= 1'b0; cpy_ack <= !cpy_ack;
              tinv <= 1'b1; tinv_tag <= cpy_d[10:1];
              st <= S_IDLE;
            end else begin
              logic [1:0] p;
              logic [3:0] left;
              p = next_bit(cpy_left, 2'd0);
              left = cpy_left;
              left[p] = 1'b0;
              `ISSUE(1'b0, tv_word({cpy_s, cpy_g, p}), 16'h0000, 2'b11)
              `META(M_CPY, 2'd0, 1'b0, {5'd0, p}, 8'd0)
              cpy_left <= left;
              if (left == 4'h0) st <= S_CPY_WAIT;
            end
          end
          S_CPY_WAIT: if (!op_valid && mq_empty) begin cpy_left <= cpy_pl; st <= S_CPY_WR; end
          S_CPY_WR: begin
            logic [1:0] p;
            logic [3:0] left;
            p = next_bit(cpy_left, 2'd0);
            left = cpy_left;
            left[p] = 1'b0;
            `ISSUE(1'b1, tv_word({cpy_d, cpy_g, p}), cpy_buf[p], 2'b11)
            cpy_left <= left;
            if (left == 4'h0) begin
              cpy_g <= cpy_g + 5'd1;
              if (cpy_g == 5'd31) begin
                cpy_busy <= 1'b0; cpy_ack <= !cpy_ack;
                tinv <= 1'b1; tinv_tag <= cpy_d[10:1];
              end
              st <= S_IDLE;
            end
          end
          default: st <= S_IDLE;
        endcase
      end
    end
  end
`undef ISSUE
`undef META
endmodule

// A display line cache: 512 x 16, written 32 bits at a time (two words), read 16 bits registered (one block RAM).
module x68k_line_cache (
  input  logic        wclk,
  input  logic        we,
  input  logic [7:0]  waddr,
  input  logic [31:0] wdata,
  input  logic        rclk,
  input  logic [8:0]  raddr,
  output logic [15:0] q
);
  logic [15:0] mem [512];
  always_ff @(posedge wclk)
    if (we) for (int i = 0; i < 2; i++) mem[{waddr, 1'(i)}] <= wdata[16*i +: 16];
  always_ff @(posedge rclk) q <= mem[raddr];
endmodule
