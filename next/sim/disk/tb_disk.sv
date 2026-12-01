// Testbench: the disk controller (x68k_disk with its firmware) against an SD card model holding a FAT image made by
// make_card_image.py, the KS3 firmware's SRAM contents (config block and chosen names, through the aux port), and a
// model of the core's MiSTer disk interface.
//
// Checks: the card is initialised and the images found; FDD0 (GAME.XDF) and HDD (DISK.HDS) are mounted with their
// sizes, and the SASI disk (DISK.HDF, slot 2, in 3 pieces) too; FDD1's choice, README.TXT, is refused (not a disk
// image) and the drive left empty; the final debug code says so; the 68000 is released; the disk menu's list leaves
// README.TXT out; the fragmented FRAG.XDF (5 pieces) inserted from the menu reads back; sector reads return the image's bytes at the
// right sectors (first, middle, last); a read past the end returns no data; a written
// sector lands in the image on the card, and reading it back returns it; a sector damaged in transfer (bad CRC) is
// read again; the disk menu (DRIVE button, keys) lists the FDD folder over the picture, inserts an image in drive 0
// and ejects drive 1; the battery SRAM's image (SRAM.DAT) is loaded through slot 3 before the 68000 starts, and
// saved back 2 s after the 68000 writes its SRAM.
// Run: run_disk.ps1 [-Fat fat32|fat16] [-Netlist]
`timescale 1ns/1ps
module tb_disk;
  logic clk = 1'b0;
  always #12.5 clk = !clk;                          // 40 MHz
  logic rst = 1'b1;

  wire        sd_cs_n, sd_sclk, sd_mosi;
  logic       sd_miso;
  wire [20:0] aux_addr;
  wire [15:0] aux_wdat;
  wire        aux_req, aux_we;
  logic [15:0] aux_rdat;
  logic       aux_ack;
  wire [7:0]  mist_mounted, mist_readonly, mist_ack;
  wire [63:0] mist_imgsize;
  logic [31:0] mist_lba = '0;
  logic [7:0] mist_rd = '0, mist_wr = '0;
  wire [8:0]  mist_buffaddr;
  wire [7:0]  mist_buffdout;
  wire        mist_buffwr;
  logic [7:0] mist_buffdin;
  wire        core_release;

`ifdef NETLIST
  x68k_disk dut (
`else
  x68k_disk #(.FW_HEX("../fw/fw.hex"),
              .FW_HEX_HI("../fw/fw_hi.hex")) dut (
`endif
    .clk, .rst, .sd_cs_n, .sd_sclk, .sd_mosi, .sd_miso,
    .aux_addr, .aux_wdat, .aux_req, .aux_we, .aux_rdat, .aux_ack,
    .mist_mounted, .mist_readonly, .mist_imgsize, .mist_lba, .mist_rd, .mist_wr, .mist_ack,
    .mist_buffaddr, .mist_buffdout, .mist_buffwr, .mist_buffdin, .core_release, .dbg_code, .dbg_retries,
    .osd_we, .osd_addr, .osd_wdata, .osd_on, .menu_btn, .menu_kbd(1'b0), .menu_kev, .menu_key, .joy(32'd0),
    .sram_ld, .sram_st, .sram_wr, .hdmi_audio, .midi_en, .turbo);
  wire  sram_ld, sram_st, hdmi_audio, midi_en, turbo;
  logic sram_wr = 1'b0;
  int sram_loads = 0, sram_saves = 0, sram_bad = 0;
  logic sram_loaded_early = 1'b0;
  wire [7:0] dbg_retries, dbg_code;
  // the disk menu: the overlay's RAM as written, the DRIVE button, Next keys
  wire        osd_we, osd_on;
  wire [10:0] osd_addr;
  wire [7:0]  osd_wdata;
  logic       menu_btn = 1'b0, menu_kev = 1'b0;
  logic [5:0] menu_key = '0;
  logic [7:0] osd_mem [2048];
  always @(posedge clk) if (osd_we) osd_mem[osd_addr] <= osd_wdata;
  // the text at an overlay row and column, ink only (the inverse bit dropped)
  function automatic string osd_text(input int row, input int col, input int n);
    string s = "";
    for (int i = 0; i < n; i++) s = {s, string'(8'(osd_mem[row * 32 + col + i] & 8'h7F))};
    return s;
  endfunction
  task automatic menu_press(input logic [5:0] k);
    @(posedge clk); menu_key <= k; menu_kev <= 1'b1;
    @(posedge clk); menu_kev <= 1'b0;
    #3ms;
  endtask

  int errors = 0, checks = 0;
  function automatic logic [7:0] pattern(input int fid, input int s, input int k);
    return 8'(((fid << 5) ^ (s * 7) ^ k ^ (s >> 8)));
  endfunction

  // ---------------------------------------------------------------------------------------------- SD card model
  logic [7:0] card [int][512];                      // sparse: sectors not loaded are zero
  string      hexfile;
  initial begin
    int fd, s;
    string line;
    if (!$value$plusargs("CARD=%s", hexfile)) hexfile = "../sim_disk/card_fat32.hex";
    fd = $fopen(hexfile, "r");
    if (fd == 0) begin $display("FAIL cannot open %s", hexfile); $finish; end
    while ($fgets(line, fd)) begin
      logic [4095:0] v;
      if ($sscanf(line, "%h %h", s, v) == 2)
        for (int k = 0; k < 512; k++) card[s][k] = v[4095 - 8 * k -: 8];
    end
    $fclose(fd);
    $display("card: %0d sectors loaded from %s", card.num(), hexfile);
  end
  function automatic logic [7:0] card_byte(input int s, input int k);
    return card.exists(s) ? card[s][k] : 8'h00;
  endfunction
  // the data CRC an SD card sends: CRC-16-CCITT from 0, MSB first
  function automatic logic [15:0] crc16(input logic [15:0] c, input logic [7:0] d);
    for (int i = 7; i >= 0; i--) c = {c[14:0], 1'b0} ^ ((c[15] ^ d[i]) ? 16'h1021 : 16'h0000);
    return c;
  endfunction
  int corrupt_read = -1;                             // this read (by count) arrives with one byte damaged

  // SPI mode 0, byte level: a byte arrives on 8 rising edges; the reply bytes go out MSB first, the first bit valid
  // when CS falls or after the previous byte's last falling edge.
  logic [7:0] rx, tx_q [$], tx;
  int  bitn = 0;
  logic [7:0] cmd [6];
  int  cmd_n = 0;
  int  acmd41_tries = 0;
  logic app = 1'b0, idle = 1'b1;
  // write data phase
  int  wr_state = 0, wr_n = 0, wr_lba;
  logic [7:0] wr_buf [512];
  int  reads = 0, writes = 0;

  always @(negedge sd_cs_n) begin bitn = 0; cmd_n = 0; tx = tx_q.size() ? tx_q[0] : 8'hFF; end
  always @(posedge sd_sclk) if (!sd_cs_n) begin
    rx = {rx[6:0], sd_mosi};
    bitn++;
    if (bitn == 8) begin
      bitn = 0;
      if (tx_q.size()) void'(tx_q.pop_front());
      card_rx(rx);
    end
  end
  always @(negedge sd_sclk) if (!sd_cs_n) begin
    if (bitn == 0) tx = tx_q.size() ? tx_q[0] : 8'hFF;
    else tx = {tx[6:0], 1'b1};
  end
  assign sd_miso = sd_cs_n ? 1'b1 : tx[7];

  task automatic reply(input logic [7:0] b); tx_q.push_back(b); endtask
  task automatic card_rx(input logic [7:0] b);
    if (wr_state == 1) begin                         // waiting for the data token
      if (b == 8'hFE) begin wr_state = 2; wr_n = 0; end
      return;
    end
    if (wr_state == 2) begin                         // 512 bytes, then 2 CRC
      if (wr_n < 512) wr_buf[wr_n] = b;
      wr_n++;
      if (wr_n == 514) begin
        for (int k = 0; k < 512; k++) card[wr_lba][k] = wr_buf[k];
        writes++;
        reply(8'h05); reply(8'h00); reply(8'h00); reply(8'h00);   // accepted, then busy
        wr_state = 0;
      end
      return;
    end
    if (cmd_n == 0 && b[7:6] != 2'b01) return;      // not a command start: filler
    cmd[cmd_n++] = b;
    if (cmd_n < 6) return;
    cmd_n = 0;
    begin
      int c;
      logic [31:0] arg;
      c = cmd[0][5:0];
      arg = {cmd[1], cmd[2], cmd[3], cmd[4]};
      reply(8'hFF);                                  // Ncr: one byte of delay
      case (c)
        0:  begin idle = 1'b1; reply(8'h01); end
        8:  begin reply(8'h01); reply(8'h00); reply(8'h00); reply(8'h01); reply(8'hAA); end
        55: begin app = 1'b1; reply(idle ? 8'h01 : 8'h00); end
        41: if (app) begin
              app = 1'b0;
              acmd41_tries++;
              if (acmd41_tries >= 3) begin idle = 1'b0; reply(8'h00); end else reply(8'h01);
            end else reply(8'h05);
        58: begin reply(8'h00); reply(8'hC0); reply(8'hFF); reply(8'h80); reply(8'h00); end   // OCR: CCS = 1 (SDHC)
        17: begin
              reply(8'h00); reply(8'hFF); reply(8'hFF); reply(8'hFE);
              begin
                logic [15:0] crc = '0;
                for (int k = 0; k < 512; k++) begin
                  crc = crc16(crc, card_byte(arg, k));
                  // a transfer error: the CRC is of the card's data, one byte arrives wrong
                  reply((reads == corrupt_read && k == 100) ? ~card_byte(arg, k) : card_byte(arg, k));
                end
                reply(crc[15:8]); reply(crc[7:0]);
              end
              reads++;
            end
        24: begin reply(8'h00); wr_state = 1; wr_lba = arg; end
        16: reply(idle ? 8'h01 : 8'h00);
        default: reply(8'h04);                       // illegal command
      endcase
    end
  endtask

  // ---------------------------------------------------------------------------------------------- the KS3 firmware's SRAM
  // page 248 (word 1F0000): config block; page 249 (word 1F2000): the names. Byte 2n is the low half of word n.
  logic [7:0] cfg [256], names [64];
  initial begin
    string path = "/MACHINES/X68000/";
    // floppy disk 1: a text file, as the Next's file selector offers every file in the folder; it must be refused
    string nm [4] = '{"GAME.XDF", "README.TXT", "DISK.HDS", "DISK.HDF"};
    foreach (cfg[i]) cfg[i] = 8'h00;
    foreach (names[i]) names[i] = 8'h00;
    cfg[16] = 1; cfg[17] = 1; cfg[18] = 1; cfg[19] = 1;   // all four pickers chose a file
    cfg[6] = 1;                                      // the Next's HDMISound: yes (core.cfg's hdmi=dvi overrides it)
    for (int i = 0; i < path.len(); i++) cfg[32 + i] = path[i];
    for (int f = 0; f < 4; f++) for (int i = 0; i < nm[f].len(); i++) names[16 * f + i] = nm[f][i];
  end
  int aux_reads = 0;
  logic [15:0] lst [int];                           // the menu's file list (1F4000-)
  always @(posedge clk) begin
    if (!aux_req) aux_ack <= 1'b0;
    else if (!aux_ack) begin
      repeat (5) @(posedge clk);                     // the memory system takes a few slots
      if (aux_we) begin                              // only the picker results and the menu's list may be written
        if (aux_addr >= 21'h1F4000 && aux_addr < 21'h1F4800) lst[aux_addr] = aux_wdat;
        else if (aux_addr >= 21'h1F0000 && aux_addr < 21'h1F0080)
          {cfg[2 * (aux_addr - 21'h1F0000) + 1], cfg[2 * (aux_addr - 21'h1F0000)]} = aux_wdat;
        else if (aux_addr >= 21'h1F2000 && aux_addr < 21'h1F2020)
          {names[2 * (aux_addr - 21'h1F2000) + 1], names[2 * (aux_addr - 21'h1F2000)]} = aux_wdat;
        else begin $display("FAIL the controller wrote SRAM %06h", aux_addr); errors++; end
      end
      if (aux_addr >= 21'h1F4000 && aux_addr < 21'h1F4800) aux_rdat <= lst.exists(aux_addr) ? lst[aux_addr] : 16'h0000;
      else if (aux_addr >= 21'h1F0000 && aux_addr < 21'h1F0080)
        aux_rdat <= {cfg[2 * (aux_addr - 21'h1F0000) + 1], cfg[2 * (aux_addr - 21'h1F0000)]};
      else if (aux_addr >= 21'h1F2000 && aux_addr < 21'h1F2020)
        aux_rdat <= {names[2 * (aux_addr - 21'h1F2000) + 1], names[2 * (aux_addr - 21'h1F2000)]};
      else aux_rdat <= 16'hA5A5;
      aux_ack <= 1'b1;
      aux_reads++;
    end
  end

  // ---------------------------------------------------------------------------------------------- the core's side
  logic [63:0] mount_size [8];
  logic [7:0]  mounted_seen = '0;
  int          mount_cnt [8] = '{default: 0};
  logic [7:0]  mnt_q = '0;
  always @(posedge clk) begin
    mnt_q <= mist_mounted;
    for (int i = 0; i < 8; i++) if (mist_mounted[i] && !mnt_q[i]) begin
      mounted_seen[i] <= 1'b1; mount_size[i] <= mist_imgsize; mount_cnt[i] <= mount_cnt[i] + 1;
      $display("%t mount slot %0d: %0d bytes, read-only %b", $time, i, mist_imgsize, mist_readonly[i]);
    end
  end

  // the core's sector buffer: the controller writes it on reads, reads it (one clock later) on writes
  logic [7:0] cbuf [512];
  int         cbuf_n;
  always @(posedge clk) begin
    if (mist_buffwr) begin cbuf[mist_buffaddr] <= mist_buffdout; cbuf_n <= cbuf_n + 1; end
    mist_buffdin <= cbuf[mist_buffaddr];
  end

  task automatic core_xfer(input int slot, input logic wr, input int lba, output int nbytes);
    @(posedge clk);
    cbuf_n <= 0;
    mist_lba <= lba;
    if (wr) mist_wr[slot] <= 1'b1; else mist_rd[slot] <= 1'b1;
    fork : t
      begin wait (mist_ack[slot]); end
      begin #50ms; $display("FAIL slot %0d %s %0d: no acknowledge", slot, wr ? "write" : "read", lba); errors++; end
    join_any
    disable t;
    @(posedge clk);
    mist_rd[slot] <= 1'b0; mist_wr[slot] <= 1'b0;   // as the core does: drop the request on the acknowledge
    fork : t2
      begin wait (!mist_ack[slot]); end
      begin #50ms; $display("FAIL slot %0d: acknowledge stuck", slot); errors++; end
    join_any
    disable t2;
    @(posedge clk);
    nbytes = cbuf_n;
  endtask

  task automatic check_read(input int slot, input int fid, input int lba, input logic expect_data);
    int n, bad;
    core_xfer(slot, 1'b0, lba, n);
    checks++;
    if (!expect_data) begin
      if (n != 0) begin $display("FAIL slot %0d sector %0d: %0d bytes, expected none", slot, lba, n); errors++; end
      else $display("ok   slot %0d sector %0d: no data, as expected", slot, lba);
      return;
    end
    bad = 0;
    for (int k = 0; k < 512; k++) if (cbuf[k] !== pattern(fid, lba, k)) bad++;
    // a sector read again after a CRC error writes the buffer again: whole repeats are fine, the last one counts
    if (n == 0 || n % 512 != 0 || bad) begin
      $display("FAIL slot %0d sector %0d: %0d bytes, %0d wrong (first: %02h, expected %02h)", slot, lba, n, bad,
               cbuf[0], pattern(fid, lba, 0));
      errors++;
    end else $display("ok   slot %0d sector %0d: 512 bytes as in the image", slot, lba);
  endtask

`ifdef TRACE
  int tr = 0;
  always @(posedge clk) if (!rst && tr < 60 && (dut.mem_rstrb || dut.mem_wmask != 0)) begin
    tr++;
    $display("%t cpu %s %04h wmask %b wdata %08h rdata(next) ", $time, dut.mem_rstrb ? "rd" : "WR", dut.mem_addr[15:0],
             dut.mem_wmask, dut.mem_wdata);
  end
`endif
  // ---------------------------------------------------------------------------------------------- the run
  initial begin
    int n;
    repeat (20) @(posedge clk);
    rst <= 1'b0;
    fork : boot
      begin wait (core_release); end
      begin #3s; $display("FAIL the 68000 was never released"); errors++; end
    join_any
    disable boot;
    $display("%t 68000 released: %0d card reads, %0d SRAM reads", $time, reads, aux_reads);
    checks += 5;
    if (!mounted_seen[0] || mount_size[0] != 1261568) begin $display("FAIL FDD0 not mounted with 1,261,568 bytes"); errors++; end
    if (mounted_seen[1]) begin $display("FAIL FDD1 mounted README.TXT (%0d bytes), not a disk image", mount_size[1]); errors++; end
    if (!mounted_seen[4] || mount_size[4] != 4194304) begin $display("FAIL HDD not mounted with 4 MB"); errors++; end
    if (!mounted_seen[2] || mount_size[2] != 2097152) begin $display("FAIL SASI HDD not mounted with 2 MB"); errors++; end
    if (dbg_code != 8'h9D) begin $display("FAIL final debug code %02h, expected 9D (FDD0, SxSI, SASI; a file refused)", dbg_code); errors++; end
    else $display("ok   debug code 9D: FDD0, SxSI and SASI mounted; FDD1's README.TXT refused");
    checks++;
    if (sram_loads != 1 || sram_bad != 0 || !sram_loaded_early) begin
      $display("FAIL SRAM load: %0d loads, %0d bytes wrong, %s the 68000 started", sram_loads, sram_bad,
               sram_loaded_early ? "before" : "not before");
      errors++;
    end else $display("ok   SRAM.DAT loaded through slot 3 before the 68000 started");
    checks++;
    if (hdmi_audio !== 1'b0 || midi_en !== 1'b1 || turbo !== 1'b1) begin
      $display("FAIL core.cfg HDMI=DVI, MIDI=ON, TURBO=ON: hdmi_audio %b, midi_en %b, turbo %b", hdmi_audio, midi_en,
               turbo);
      errors++;
    end else $display("ok   core.cfg's HDMI=DVI overrides the Next's HDMISound; MIDI=ON and TURBO=ON turn them on");
    // the selection is consumed: the "chosen" flags and the names cleared, the core path kept
    checks++;
    begin
      int left = 0;
      for (int i = 16; i < 32; i++) if (cfg[i] != 0) left++;
      for (int i = 0; i < 64; i++) if (names[i] != 0) left++;
      if (left || cfg[32] != "/") begin $display("FAIL picker results not cleared (%0d bytes left)", left); errors++; end
      else $display("ok   picker results consumed");
    end

    // one damaged transfer: the firmware must see the CRC error, read the sector again and count the retry
    corrupt_read = reads;
    check_read(0, 1, 0, 1);
    checks++;
    if (dbg_retries != 8'd1) begin $display("FAIL retries %0d after one damaged transfer, expected 1", dbg_retries); errors++; end
    else $display("ok   damaged transfer read again (1 retry)");
    check_read(0, 1, 1234, 1);
    check_read(0, 1, 2463, 1);                       // the last sector of the floppy
    check_read(0, 1, 2464, 0);                       // past the end
    check_read(1, 7, 0, 0);                          // drive 1 empty: README.TXT was refused
    check_read(4, 3, 0, 1);
    check_read(4, 3, 4321, 1);
    check_read(4, 3, 8191, 1);
    for (int s = 0; s < 4096; s += 509) check_read(2, 6, s, 1);   // the SASI disk, across its pieces
    check_read(2, 6, 4095, 1);
    check_read(2, 6, 4096, 0);                       // past the end
    // a write: the core's buffer holds new data; it must land on the card and read back
    for (int k = 0; k < 512; k++) cbuf[k] = 8'(k * 13 + 7);
    core_xfer(4, 1'b1, 100, n);
    begin
      int bad = 0;
      int lba;
      checks++;
      lba = -1;
      // find the image's sector 100 on the card: its old contents are gone, so look for the new
      foreach (card[s]) if (card[s][0] == 8'(7) && card[s][1] == 8'(20) && card[s][511] == 8'(511 * 13 + 7)) lba = s;
      if (writes != 1 || lba < 0) begin $display("FAIL the written sector didn't reach the card (%0d writes)", writes); errors++; end
      else $display("ok   write: image sector 100 went to card sector %0d", lba);
      for (int k = 0; k < 512; k++) cbuf[k] = 8'h00;
      core_xfer(4, 1'b0, 100, n);
      for (int k = 0; k < 512; k++) if (cbuf[k] !== 8'(k * 13 + 7)) bad++;
      checks++;
      if (bad) begin $display("FAIL read-back of the written sector: %0d bytes wrong", bad); errors++; end
      else $display("ok   write read back");
    end
    // ---- the disk menu: the DRIVE button opens it over the picture
    begin
      int mounts0, mounts1;
      menu_btn = 1'b1; #1ms; menu_btn = 1'b0;
      fork
        begin wait (osd_on); end
        begin #200ms; end
      join_any
      disable fork;
      #3ms;
      checks++;
      if (!osd_on) begin $display("FAIL the menu didn't open"); errors++; end
      else if (osd_text(0, 1, 12) != "FLOPPY DISKS" || osd_text(5, 3, 7) != "(eject)" || osd_text(6, 3, 8) != "GAME.XDF"
               || osd_text(7, 3, 8) != "FRAG.XDF" || osd_text(8, 3, 8) != "GAME.DIM" || osd_text(9, 3, 10) == "README.TXT"
               || osd_text(2, 12, 8) != "GAME.XDF" || osd_text(3, 12, 7) != "(empty)")
      begin
        $display("FAIL menu text: [%s] [%s] [%s] [%s] [%s] [%s] [%s] [%s]", osd_text(0, 1, 12), osd_text(5, 3, 7),
                 osd_text(6, 3, 8), osd_text(7, 3, 8), osd_text(8, 3, 8), osd_text(9, 3, 10), osd_text(2, 12, 8),
                 osd_text(3, 12, 7));
        errors++;
      end else $display("ok   menu open: drives GAME.XDF / (empty), list (eject), GAME.XDF, FRAG.XDF, GAME.DIM (no README.TXT)");
      // DOWN, DOWN, ENTER: FRAG.XDF into drive 0; the menu closes
      mounts0 = mount_cnt[0];
      menu_press(6'd55); menu_press(6'd55);
      checks++;
      if (!(osd_mem[7 * 32 + 3] & 8'h80)) begin $display("FAIL the cursor isn't on FRAG.XDF"); errors++; end
      else $display("ok   cursor moved to FRAG.XDF");
      menu_press(6'd30);
      #200ms;
      checks++;
      if (mount_cnt[0] != mounts0 + 1 || mount_size[0] != 1261568 || osd_on) begin
        $display("FAIL insert: %0d mounts of drive 0, size %0d, menu %s", mount_cnt[0] - mounts0, mount_size[0],
                 osd_on ? "still open" : "closed");
        errors++;
      end else $display("ok   ENTER inserted FRAG.XDF in drive 0 and closed the menu");
      for (int s = 0; s < 2464; s += 311) check_read(0, 2, s, 1);   // drive 0 now reads the fragmented image,
      check_read(0, 2, 2463, 1);                                    // across its 5 pieces
      // again: SPACE (drive 1), ENTER on (eject)
      menu_btn = 1'b1; #1ms; menu_btn = 1'b0;
      #20ms;
      mounts1 = mount_cnt[1];
      menu_press(6'd35);
      menu_press(6'd30);
      #200ms;
      checks++;
      if (mount_cnt[1] != mounts1 + 1 || mount_size[1] != 0 || osd_on) begin
        $display("FAIL eject: %0d mounts of drive 1, size %0d", mount_cnt[1] - mounts1, mount_size[1]); errors++;
      end else $display("ok   SPACE, ENTER on (eject): drive 1 ejected");
      check_read(1, 2, 0, 0);                        // nothing in drive 1
      // the options page: SPACE twice from drive 0, ENTER (HDMI sound on), DOWN, ENTER (MIDI off), DOWN, ENTER
      // (turbo off); the menu stays open
      menu_btn = 1'b1; #1ms; menu_btn = 1'b0;
      #20ms;
      menu_press(6'd35); menu_press(6'd35);
      menu_press(6'd30);
      menu_press(6'd55); menu_press(6'd30);
      menu_press(6'd55); menu_press(6'd30);
      #50ms;
      checks++;
      if (hdmi_audio !== 1'b1 || midi_en !== 1'b0 || turbo !== 1'b0 || !osd_on || !(osd_mem[4 * 32 + 1] & 8'h80) ||
          !(osd_mem[8 * 32 + 3] & 8'h80)) begin
        $display("FAIL options: hdmi_audio %b, midi_en %b, turbo %b, menu %s", hdmi_audio, midi_en, turbo,
                 osd_on ? "open" : "closed");
        errors++;
      end else $display("ok   OPTIONS page: HDMI sound, MIDI out and CPU turbo changed, the menu still open");
      menu_press(6'd46);                             // BREAK: close
      #50ms;
      // a DIM image (256-byte header: its last 512-byte block on the card is half full): (eject), GAME.XDF,
      // FRAG.XDF, GAME.DIM; ENTER inserts it in drive 0
      menu_btn = 1'b1; #1ms; menu_btn = 1'b0;
      #20ms;
      mounts0 = mount_cnt[0];
      menu_press(6'd55); menu_press(6'd55); menu_press(6'd55);
      menu_press(6'd30);
      #200ms;
      checks++;
      if (mount_cnt[0] != mounts0 + 1 || mount_size[0] != 1261824) begin
        $display("FAIL DIM insert: %0d mounts, size %0d", mount_cnt[0] - mounts0, mount_size[0]); errors++;
      end else $display("ok   GAME.DIM inserted in drive 0 with its size, 1,261,824 bytes");
      check_read(0, 5, 0, 1);
      check_read(0, 5, 2464, 1);                     // the last block: the image's final 256 bytes
    end

    // ---- the battery SRAM written: saved 2 s later
    begin
      int w0, found;
      w0 = writes;
      @(posedge clk); sram_wr <= 1'b1; @(posedge clk); sram_wr <= 1'b0;
      #1500ms;
      checks++;
      if (sram_saves != 0) begin $display("FAIL SRAM saved within 1.5 s of the write"); errors++; end
      #1500ms;
      found = 0;
      foreach (card[s]) if (card[s][0] == 8'(5 * 5 + 1) && card[s][511] == 8'(5 * 5 + 511 * 3 + 1)) found++;
      checks++;
      if (sram_saves != 1 || writes - w0 != 32 || found != 1) begin
        $display("FAIL SRAM save: %0d saves, %0d card writes, sector 5 found %0d times", sram_saves, writes - w0, found);
        errors++;
      end else $display("ok   the SRAM saved to SRAM.DAT 2 s after the 68000 wrote it (32 sectors)");
    end

    $display("%s: %0d checks, %0d errors", errors ? "FAILED" : "PASSED", checks, errors);
    $finish;
  end
  initial begin #16s; $display("FAIL timeout"); $finish; end

  // ---------------------------------------------------------------------------------------------- sramcont model
  // the core's SRAM controller: on a load, read the image's 32 sectors through slot 3; on a save, write them
  initial forever begin
    int n;
    @(posedge clk);
    if (sram_ld) begin
      for (int s = 0; s < 32; s++) begin
        core_xfer(3, 1'b0, s, n);
        if (n == 0) sram_bad++;
        for (int k = 0; k < 512; k++) if (cbuf[k] !== pattern(4, s, k)) sram_bad++;
      end
      sram_loads++;
      if (!core_release) sram_loaded_early = 1'b1;
    end
    if (sram_st) begin
      for (int s = 0; s < 32; s++) begin
        for (int k = 0; k < 512; k++) cbuf[k] = 8'(s * 5 + k * 3 + 1);
        core_xfer(3, 1'b1, s, n);
      end
      sram_saves++;
    end
  end
endmodule
