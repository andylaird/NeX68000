// Equivalence check: the upstream DMA channel (dma1ch) against the one-adder version (dma1ch_new, made from
// next/tools/patch_dma1ch.py with the entity renamed). Both get the same stimulus; every output is
// compared every clock.
//
// Each trial resets both, programs a random channel set-up the way software does (DCR, OCR, SCR, MTC, MAR, DAR,
// BTC, BAR, NIV/EIV, CPR; then CCR with STR), and runs it with a random bus: a grant (busact) a few clocks after
// busreq, b_ack a few clocks after b_as, random read data, random DRQ / PCL / DONE / IACK, and now and then a
// register read or write in the middle of the transfer. MAR and DAR start anywhere, including just below the 32-bit
// wrap; every step size of both registers (MAR +-1/2/4, -3; DAR +-1/2/4/8, -3, -6) is counted to show coverage.
`timescale 1ns/1ps
module tb_dma1ch_equiv;
  logic clk = 1'b0;
  always #5 clk = !clk;

  // ---- shared stimulus
  logic        rstn = 1'b0, ce = 1'b1;
  logic [5:0]  regaddr = '0;
  logic [15:0] regwdat = '0, b_indat = '0;
  logic        regrd = 1'b0;
  logic [1:0]  regwr = '0;
  logic        iack = 1'b0, busact = 1'b0, b_ack = 1'b1, drq = 1'b0, pcli = 1'b1, donei = 1'b0;   // donei is active high here
  logic        is_ch3 = 1'b0, scsi_mode = 1'b0;

  // ---- outputs of each
  typedef struct packed {
    logic [15:0] regrdat; logic irq; logic [7:0] ivect; logic busreq, buschk, reqg; logic [1:0] bt, br, pri;
    logic [15:0] b_outdat; logic b_doe; logic [23:0] b_addr; logic b_as, b_rwn, b_uds, b_lds;
    logic dack, d_rd, d_wr, pclo, doneo, dtc, sabevt_out;
  } outs_t;
  outs_t o_ref, o_new;

  dma1ch u_ref (.regaddr, .regrdat(o_ref.regrdat), .regwdat, .regrd, .regwr, .irq(o_ref.irq), .ivect(o_ref.ivect),
    .iack, .busreq(o_ref.busreq), .busact, .buschk(o_ref.buschk), .reqg(o_ref.reqg), .bt(o_ref.bt), .br(o_ref.br),
    .pri(o_ref.pri), .b_indat, .b_outdat(o_ref.b_outdat), .b_doe(o_ref.b_doe), .b_addr(o_ref.b_addr),
    .b_as(o_ref.b_as), .b_rwn(o_ref.b_rwn), .b_uds(o_ref.b_uds), .b_lds(o_ref.b_lds), .b_ack, .drq,
    .dack(o_ref.dack), .d_rd(o_ref.d_rd), .d_wr(o_ref.d_wr), .pcli, .pclo(o_ref.pclo), .donei, .doneo(o_ref.doneo),
    .dtc(o_ref.dtc), .clk, .ce, .is_ch3, .scsi_mode, .rstn, .sabevt_out(o_ref.sabevt_out));
  dma1ch_new u_new (.regaddr, .regrdat(o_new.regrdat), .regwdat, .regrd, .regwr, .irq(o_new.irq), .ivect(o_new.ivect),
    .iack, .busreq(o_new.busreq), .busact, .buschk(o_new.buschk), .reqg(o_new.reqg), .bt(o_new.bt), .br(o_new.br),
    .pri(o_new.pri), .b_indat, .b_outdat(o_new.b_outdat), .b_doe(o_new.b_doe), .b_addr(o_new.b_addr),
    .b_as(o_new.b_as), .b_rwn(o_new.b_rwn), .b_uds(o_new.b_uds), .b_lds(o_new.b_lds), .b_ack, .drq,
    .dack(o_new.dack), .d_rd(o_new.d_rd), .d_wr(o_new.d_wr), .pcli, .pclo(o_new.pclo), .donei, .doneo(o_new.doneo),
    .dtc(o_new.dtc), .clk, .ce, .is_ch3, .scsi_mode, .rstn, .sabevt_out(o_new.sabevt_out));

  // ---- compare every clock (just before the edge, when everything has settled)
  longint cycles = 0, mismatches = 0, bus_cycles = 0, active_cycles = 0;
  int started = 0, completed = 0;
  logic act_seen, coc_seen;
  always @(posedge clk) begin
    if (u_ref.CHactive) act_seen <= 1'b1;
    if (u_ref.S_COC) coc_seen <= 1'b1;
  end
  always @(posedge clk) #9 if (rstn) begin      // 1 ns before the next rising edge: everything has settled
    cycles++;
    if (o_ref !== o_new) begin
      mismatches++;
      if (mismatches <= 10)
        $display("%t MISMATCH ref %h new %h (b_addr %06h/%06h regrdat %04h/%04h)", $time, o_ref, o_new,
                 o_ref.b_addr, o_new.b_addr, o_ref.regrdat, o_new.regrdat);
    end
    if (!o_ref.b_as) bus_cycles++;
    if (o_ref.busreq) active_cycles++;
  end

  // step coverage: how often each of the reference channel's step enables fires (on a clock with ce)
  localparam int NS = 19;
  string step_name [NS] = '{"MAR+1", "MAR+2", "MAR+4", "MAR-1", "MAR-2", "MAR-3", "MAR-4",
                            "DAR+8", "DAR-8", "DAR+4", "DAR-4", "DAR-6", "DAR-3", "DAR+2", "DAR-2", "DAR+1", "DAR-1",
                            "MTC-1", "MTC-2"};
  longint step_n [NS];
  always @(posedge clk) if (rstn && ce) begin
    logic [NS-1:0] f;
    f = {u_ref.MTC_dec2, u_ref.MTC_dec, u_ref.DAR_decb, u_ref.DAR_incb, u_ref.DAR_decw, u_ref.DAR_incw, u_ref.DAR_dec3, u_ref.DAR_dec6,
         u_ref.DAR_decl, u_ref.DAR_incl, u_ref.DAR_dec8, u_ref.DAR_inc8,
         u_ref.MAR_decl, u_ref.MAR_dec3, u_ref.MAR_decw, u_ref.MAR_decb, u_ref.MAR_incl, u_ref.MAR_incw, u_ref.MAR_incb};
    for (int i = 0; i < NS; i++) if (f[i] === 1'b1) step_n[i]++;
  end

  // ---- bus and device models
  logic bus_on = 1'b0;
  logic ce_s = 1'b1;                            // ce as the channels sampled it at the last rising edge
  always @(posedge clk) ce_s <= ce;
  always @(negedge clk) begin
    // grant a few clocks after a request, release with it
    if (!o_ref.busreq) busact <= 1'b0;
    else if (!busact && $urandom_range(0, 2) == 0) busact <= 1'b1;
    // acknowledge a bus cycle a few clocks after AS, release with it
    if (o_ref.b_as) b_ack <= 1'b1;
    else if (b_ack && $urandom_range(0, 3) == 0) begin b_ack <= 1'b0; b_indat <= 16'($urandom); end
    if (bus_on) begin
      drq   <= $urandom_range(0, 3) != 0;
      pcli  <= $urandom_range(0, 15) != 0;
      donei <= $urandom_range(0, 400) == 0;
      iack  <= o_ref.irq && $urandom_range(0, 7) == 0;
      ce    <= $urandom_range(0, 3) != 0;
    end else ce <= 1'b1;
  end

  // ---- register access (between transfers, and now and then during one)
  // a register write is held until a rising edge with ce, then released (one write event, as from the CPU)
  task automatic reg_wr(input logic [4:0] r, input logic [15:0] d, input logic [1:0] be = 2'b11);
    @(negedge clk); regaddr <= {r, 1'b0}; regwdat <= d; regwr <= be;
    do @(negedge clk); while (!ce_s);
    regwr <= 2'b00;
    @(negedge clk);
    while (!ce_s) @(negedge clk);              // and seen released
  endtask
  task automatic reg_rd(input logic [4:0] r);
    @(negedge clk); regaddr <= {r, 1'b0}; regrd <= 1'b1;
    repeat (2) @(negedge clk);
    regrd <= 1'b0;
  endtask

  function automatic logic [31:0] rand_addr();
    case ($urandom_range(0, 3))
      0: return 32'hFFFF_FFF0 + $urandom_range(0, 15);       // near the 32-bit wrap
      1: return $urandom_range(0, 15);                        // near zero (decrementing wraps)
      2: return 32'h00FF_FFF0 + $urandom_range(0, 15);       // near the 24-bit bus wrap
      default: return $urandom;
    endcase
  endfunction

  initial begin
    int trials;
    if (!$value$plusargs("TRIALS=%d", trials)) trials = 3000;
    for (int t = 0; t < trials; t++) begin
      logic [31:0] mar, dar, bar;
      @(negedge clk); bus_on = 1'b0; ce = 1'b1; drq = 1'b0; pcli = 1'b1; donei = 1'b0; iack = 1'b0;
      is_ch3 = $urandom_range(0, 3) == 0; scsi_mode = $urandom_range(0, 3) == 0;
      @(negedge clk); rstn = 1'b0; act_seen = 1'b0; coc_seen = 1'b0; repeat (3) @(negedge clk); rstn = 1'b1; @(negedge clk);
      mar = rand_addr(); dar = rand_addr(); bar = rand_addr();
      // DCR / OCR / SCR: mostly a valid set-up (the channel refuses invalid ones with a configuration error; 1 in 8
      // trials is fully random to exercise that too)
      begin
        logic [1:0] xrm, dtype, pcl, size, chain, reqg, mac, dac;
        logic dps, dir, btd;
        xrm = 2'($urandom); dtype = 2'($urandom); dps = 1'($urandom); pcl = 2'($urandom);
        dir = 1'($urandom); btd = 1'($urandom); size = 2'($urandom); reqg = 2'($urandom);
        chain = ($urandom_range(0, 3) == 0) ? 2'($urandom) : 2'b00;
        mac = 2'($urandom); dac = 2'($urandom);
        if ($urandom_range(0, 7) != 0) begin
          if (xrm == 2'b01) xrm = 2'b00;
          if (mac == 2'b11) mac = 2'b01;
          if (dac == 2'b11) dac = 2'b10;
          if (chain == 2'b01) chain = 2'b00;
          if (dtype[1]) size = dps ? 2'b01 : 2'b00;
          else if (dps && size == 2'b11) size = 2'b01;
          if (!dtype[1] && dps && size == 2'b00) reqg[1] = 1'b0;
          if (size == 2'b01 || size == 2'b10) begin mar[0] = 1'b0; dar[0] = 1'b0; end
          bar[0] = 1'b0;
          if (pcl == 2'b11) pcl = 2'b00;
        end
        reg_wr(5'b00010, {xrm, dtype, dps, 1'b0, pcl, dir, btd, size, chain, reqg});
        reg_wr(5'b00011, {4'h0, mac, dac, 8'h00}, 2'b10);
      end
      reg_wr(5'b00101, 16'($urandom_range(1, ($urandom_range(0, 3) == 0) ? 300 : 12)));   // MTC
      reg_wr(5'b00110, mar[31:16]); reg_wr(5'b00111, mar[15:0]);
      reg_wr(5'b01010, dar[31:16]); reg_wr(5'b01011, dar[15:0]);
      reg_wr(5'b01101, 16'($urandom_range(0, 3)));                           // BTC
      reg_wr(5'b01110, bar[31:16]); reg_wr(5'b01111, bar[15:0]);
      reg_wr(5'b10010, 16'($urandom)); reg_wr(5'b10011, 16'($urandom));       // NIV, EIV
      reg_wr(5'b10110, 16'($urandom));                                       // CPR
      reg_wr(5'b10100, 16'($urandom)); reg_wr(5'b11000, 16'($urandom));       // MFC, DFC
      reg_wr(5'b00011, {8'h00, 1'b1, 1'($urandom), 2'b00, 1'($urandom), 3'b000}, 2'b01);   // CCR: STR, CNT?, INT
      bus_on = 1'b1;
      for (int c = 0; c < 2000; c++) begin
        @(negedge clk);
        case ($urandom_range(0, 400))
          0: reg_rd(5'($urandom));
          1: reg_wr(5'b00000, 16'($urandom), 2'b10);                          // CSR: clear status bits
          2: reg_wr(5'b00011, {8'h00, 8'($urandom) & 8'h78}, 2'b01);           // CCR: CNT / HLT / SAB / INT
          default: ;
        endcase
      end
      for (int r = 0; r < 32; r++) reg_rd(5'(r));                            // every register at the end
      started += act_seen; completed += coc_seen;
    end
    $display("trials %0d: %0d started a transfer, %0d completed one", trials, started, completed);
    $display("trials %0d, cycles %0d compared, %0d with the bus busy (AS), %0d with a bus request",
             trials, cycles, bus_cycles, active_cycles);
    $write("step enables fired:"); for (int i = 0; i < NS; i++) $write(" %s %0d", step_name[i], step_n[i]);
    $display("");
    $display("%s: %0d mismatching clocks", mismatches ? "FAILED" : "PASSED", mismatches);
    $finish;
  end
endmodule
