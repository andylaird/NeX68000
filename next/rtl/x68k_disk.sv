// X68000 for the Next: the disk controller (docs/x68000-next-disks.md). A FemtoRV32 Quark (RV32I) with 12 KB of block
// RAM runs the firmware in next/fw/: it finds the disk images chosen in the KS3 firmware's picker on the SD card and
// serves the core's MiSTer disk interface (mist_*) from them. A block engine moves each sector's 512 data bytes
// between the card and the CPU's RAM or the core's disk buffer, so the CPU only handles the SD commands.
//
// CPU memory map (16-bit addresses; RAM words little-endian, as RISC-V):
//   0000-2FFF  RAM, 12 KB (code, data, stack; sector buffers for the FAT and directories)
//   8000 SPI_DATA    write: send the byte (bits 7-0) and receive one; read: the last byte received
//   8004 SPI_CTRL    bit 0 select the card (cs low), bit 1 fast clock (10 MHz; else ~400 kHz); read: bit 8 busy
//   8008 BLK_CTRL    write: start a 512-byte transfer, bits 1-0: 0 card -> RAM, 1 card -> core buffer,
//                    2 core buffer -> card, 3 RAM -> card; read: bit 0 busy
//   800C BLK_ADDR    RAM byte address of the 512 bytes (modes 0 and 3; 4-byte aligned)
//   8010 DISK_REQ    read: bits 7-0 the core's read requests (mist_rd), 15-8 its write requests (mist_wr)
//   8014 DISK_LBA    read: the core's sector number (mist_lba)
//   8018 DISK_ACK    mist_ack (bits 7-0)
//   801C DISK_MOUNT  bits 7-0 mist_mounted, 15-8 mist_readonly
//   8020 DISK_SIZE   mist_imgsize 31-0     8024 DISK_SIZEH  mist_imgsize 63-32
//   8028 AUX_ADDR    raw SRAM word address (20-0)
//   802C AUX_DATA    write: the word to write; read: the word read
//   8030 AUX_CMD     write: start an access, bit 0 = write; read: bit 0 busy
//   8034 SYS         bit 0 let the 68000 out of reset
//   8038 TIME_US     microseconds since reset (read)
//   803C DEBUG       a progress / error code the firmware writes (dbg_code), for the board's debug screen
//   8040 BLK_CRC     (read) the CRC-16 (CCITT, as the SD card's data CRC) of the last block's 512 received bytes
//   8044 RETRIES     (write) the firmware's count of sector reads repeated after a CRC error (dbg_retries)
//   8048 OSD_CTRL    write: bit 0 the disk menu's overlay on (osd_on); read: bit 0 osd_on, bit 1 the menu was asked
//                    for (DRIVE button or the keyboard; cleared by this read)
//   804C MENU_KEY    read: bit 31 a Next key was pressed while the overlay is on, bits 5-0 its number (cleared by
//                    this read)
//   8050 JOY         read: bits 15-0 pad 1, 31-16 pad 2 (sn_pads layout, 1 = pressed)
//   8054 SRAM_CTRL   write: bit 0 load the battery SRAM from slot 3, bit 1 save it (pulses: the core's pSramld,
//                    pSramst); read: bit 0 the 68000 wrote its SRAM since the last read (cleared by this read)
//   8058 OPTIONS     write/read: bit 0 HDMI with audio (data islands; 0 plain DVI, picture only), bit 1 the MIDI
//                    board present (MIDI out on the expansion connector), bit 2 CPU turbo (the 68000 at 20 MHz
//                    instead of 10). At reset: HDMI audio on, MIDI off, turbo off
//   C000-C7FF        the overlay's RAM (x68k_osd), byte writes only: characters 000-1FF, font 200-7FF
module x68k_disk #(
  parameter string FW_HEX    = "",     // firmware image ($readmemh, 32-bit words): RAM 0000-1FFF
  parameter string FW_HEX_HI = "",     // and 2000-2FFF (next/fw/build.sh: fw.hex, fw_hi.hex)
  parameter int    CLK_MHZ = 40
) (
  input  logic        clk,
  input  logic        rst,

  output logic        sd_cs_n,
  output logic        sd_sclk,
  output logic        sd_mosi,
  input  logic        sd_miso,

  output logic [20:0] aux_addr,
  output logic [15:0] aux_wdat,
  output logic        aux_req,
  output logic        aux_we,
  input  logic [15:0] aux_rdat,
  input  logic        aux_ack,

  output logic [7:0]  mist_mounted,
  output logic [7:0]  mist_readonly,
  output logic [63:0] mist_imgsize,
  input  logic [31:0] mist_lba,
  input  logic [7:0]  mist_rd,
  input  logic [7:0]  mist_wr,
  output logic [7:0]  mist_ack,
  output logic [8:0]  mist_buffaddr,
  output logic [7:0]  mist_buffdout,
  output logic        mist_buffwr,
  input  logic [7:0]  mist_buffdin,

  output logic        core_release,
  output logic [7:0]  dbg_code,
  output logic [7:0]  dbg_retries,

  // the disk menu
  output logic        osd_we,
  output logic [10:0] osd_addr,
  output logic [7:0]  osd_wdata,
  output logic        osd_on,
  input  logic        menu_btn,       // the DRIVE button, held (debounced)
  input  logic        menu_kbd,       // pulse: EXTEND + SYMBOL + D
  input  logic        menu_kev,       // pulse: a Next key pressed while the overlay is on
  input  logic [5:0]  menu_key,
  input  logic [31:0] joy,

  // the battery SRAM (the core's slot 3)
  output logic        sram_ld,
  output logic        sram_st,
  input  logic        sram_wr,        // pulse: the 68000 wrote to its SRAM (ED0000-ED3FFF)

  output logic        hdmi_audio,     // HDMI with audio (1) or plain DVI (0): core.cfg / the Next's HDMISound / menu
  output logic        midi_en,        // the MIDI board present (core.cfg / the menu)
  output logic        turbo           // the 68000 at 20 MHz (core.cfg / the menu)
);
  // ============================================================================================ CPU
  wire [31:0] mem_addr, mem_wdata;
  wire [3:0]  mem_wmask;
  wire        mem_rstrb;
  logic [31:0] mem_rdata;
  FemtoRV32 #(.RESET_ADDR(32'h0000_0000), .ADDR_WIDTH(16)) u_cpu (
    .clk, .mem_addr, .mem_wdata, .mem_wmask, .mem_rdata, .mem_rstrb, .mem_rbusy(1'b0), .mem_wbusy(1'b0),
    .reset(!rst));

  wire is_io  = mem_addr[15];
  wire is_osd = mem_addr[15:14] == 2'b11;          // C000-FFFF: the overlay's RAM (writes)
  wire is_reg = is_io && !mem_addr[14];
  // overlay byte writes: the byte lane from the write mask
  wire [1:0] wlane = mem_wmask[3] ? 2'd3 : mem_wmask[2] ? 2'd2 : mem_wmask[1] ? 2'd1 : 2'd0;
  always_ff @(posedge clk) begin
    osd_we    <= is_osd && (|mem_wmask);
    osd_addr  <= {mem_addr[10:2], wlane};
    osd_wdata <= mem_wdata[8*wlane +: 8];
  end
  wire [11:0] ram_word = mem_addr[13:2];

  // ============================================================================================ RAM (12 KB)
  // port A: the CPU; port B: the block engine (byte lanes). Two arrays, 8 KB + 4 KB: Vivado builds a byte-write
  // true dual-port RAM from byte-wide slices, so one 10 KB array (2560 deep) took four RAMB36; these take three.
  logic [31:0] ram_lo [2048];
  logic [31:0] ram_hi [1024];
  initial begin
    if (FW_HEX != "")    $readmemh(FW_HEX, ram_lo);
    if (FW_HEX_HI != "") $readmemh(FW_HEX_HI, ram_hi);
  end
  logic [31:0] ram_qa, ram_qb, qa_lo, qa_hi, qb_lo, qb_hi;
  logic        qa_sel, qb_sel;
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++)
      if (!is_io && mem_wmask[i] && !ram_word[11]) ram_lo[ram_word[10:0]][8*i +: 8] <= mem_wdata[8*i +: 8];
    qa_lo <= ram_lo[ram_word[10:0]];
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++)
      if (!is_io && mem_wmask[i] && ram_word[11]) ram_hi[ram_word[9:0]][8*i +: 8] <= mem_wdata[8*i +: 8];
    qa_hi <= ram_hi[ram_word[9:0]];
  end
  always_ff @(posedge clk) qa_sel <= ram_word[11];
  assign ram_qa = qa_sel ? qa_hi : qa_lo;
  logic [11:0] eb_word;
  logic [3:0]  eb_we;
  logic [7:0]  eb_wbyte;
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++) if (eb_we[i] && !eb_word[11]) ram_lo[eb_word[10:0]][8*i +: 8] <= eb_wbyte;
    qb_lo <= ram_lo[eb_word[10:0]];
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++) if (eb_we[i] && eb_word[11]) ram_hi[eb_word[9:0]][8*i +: 8] <= eb_wbyte;
    qb_hi <= ram_hi[eb_word[9:0]];
  end
  always_ff @(posedge clk) qb_sel <= eb_word[11];
  assign ram_qb = qb_sel ? qb_hi : qb_lo;

  // ============================================================================================ SPI
  // mode 0: MOSI changes after the falling edge, MISO is sampled on the rising edge. One bit = 2 half periods;
  // a half period is FAST_HALF clocks (10 MHz at 40 MHz) or SLOW_HALF clocks (about 400 kHz). MISO is sampled one
  // half period after the falling edge that made the card change it: at 20 MHz (25 ns) the round trip (our clock
  // output, the card's output delay of up to 14 ns, the input path) didn't fit on the board (sector reads failed).
  localparam int FAST_HALF = 2;
  localparam int SLOW_HALF = CLK_MHZ * 1000 / 800;
  logic        spi_fast, spi_cs;
  logic        sh_busy;           // a byte is being shifted
  logic [7:0]  sh_out, sh_in;
  logic [3:0]  sh_bit;            // half-bit counter, 0-15
  logic [15:0] sh_div;
  logic        sh_start;          // pulse: shift sh_tx
  logic [7:0]  sh_tx;
  logic        sh_done;           // pulse: byte complete, in sh_in
  always_ff @(posedge clk) begin
    sh_done <= 1'b0;
    if (rst) begin
      sh_busy <= 1'b0; sd_sclk <= 1'b0; sd_mosi <= 1'b1;
    end else if (sh_start && !sh_busy) begin
      sh_busy <= 1'b1; sh_out <= {sh_tx[6:0], 1'b1}; sd_mosi <= sh_tx[7]; sh_bit <= '0; sh_div <= '0;
    end else if (sh_busy) begin
      if (sh_div != (spi_fast ? 16'(FAST_HALF - 1) : 16'(SLOW_HALF - 1))) sh_div <= sh_div + 16'd1;
      else begin
        sh_div <= '0;
        sh_bit <= sh_bit + 4'd1;
        if (!sh_bit[0]) begin                       // rising edge: sample
          sd_sclk <= 1'b1;
          sh_in <= {sh_in[6:0], sd_miso};
        end else begin                              // falling edge: next bit out
          sd_sclk <= 1'b0;
          if (sh_bit == 4'd15) begin sh_busy <= 1'b0; sh_done <= 1'b1; sd_mosi <= 1'b1; end
          else begin sd_mosi <= sh_out[7]; sh_out <= {sh_out[6:0], 1'b1}; end
        end
      end
    end
  end
  assign sd_cs_n = !spi_cs;

  // ============================================================================================ block engine
  logic        blk_busy;
  logic [1:0]  blk_mode;
  logic [9:0]  blk_n;             // bytes done
  logic [13:0] blk_base;          // RAM byte address
  logic [1:0]  blk_ph;            // per byte: 0 issue, 1 wait for data (modes 2/3), 2 shifting
  logic        blk_go;
  logic [1:0]  blk_go_mode;
  logic        cpu_byte_go;       // a CPU byte transfer
  logic [7:0]  cpu_byte_tx;
  wire  [13:0] blk_byte = blk_base + 14'(blk_n);
  // the SD card's data CRC: CRC-16-CCITT (x^16 + x^12 + x^5 + 1, from 0), bytes MSB first
  logic [15:0] blk_crc;
  function automatic logic [15:0] crc16_byte(input logic [15:0] c, input logic [7:0] d);
    logic [15:0] r;
    r = c;
    for (int i = 7; i >= 0; i--) r = {r[14:0], 1'b0} ^ ((r[15] ^ d[i]) ? 16'h1021 : 16'h0000);
    return r;
  endfunction
  always_ff @(posedge clk) begin
    eb_we <= '0;
    mist_buffwr <= 1'b0;
    sh_start <= 1'b0;
    if (rst) begin
      blk_busy <= 1'b0; blk_ph <= '0;
    end else if (!blk_busy) begin
      if (cpu_byte_go) begin sh_tx <= cpu_byte_tx; sh_start <= 1'b1; end
      if (blk_go) begin blk_busy <= 1'b1; blk_mode <= blk_go_mode; blk_n <= '0; blk_ph <= '0; blk_crc <= '0; end
    end else case (blk_ph)
      2'd0: begin                                   // next byte: for sending, fetch it first
        if (blk_n == 10'd512) blk_busy <= 1'b0;
        else if (blk_mode[1]) begin
          eb_word <= blk_byte[13:2]; mist_buffaddr <= blk_n[8:0]; blk_ph <= 2'd1;
        end else begin
          sh_tx <= 8'hFF; sh_start <= 1'b1; blk_ph <= 2'd2;
        end
      end
      2'd1: blk_ph <= 2'd3;                         // the RAM / core buffer read takes a clock
      2'd3: begin
        sh_tx <= (blk_mode == 2'd2) ? mist_buffdin : ram_qb[8*blk_byte[1:0] +: 8];
        sh_start <= 1'b1; blk_ph <= 2'd2;
      end
      2'd2: if (sh_done) begin                      // byte complete
        if (blk_mode == 2'd0) begin
          eb_word <= blk_byte[13:2]; eb_wbyte <= sh_in; eb_we <= 4'b0001 << blk_byte[1:0];
        end else if (blk_mode == 2'd1) begin
          mist_buffaddr <= blk_n[8:0]; mist_buffdout <= sh_in; mist_buffwr <= 1'b1;
        end
        if (!blk_mode[1]) blk_crc <= crc16_byte(blk_crc, sh_in);
        blk_n <= blk_n + 10'd1; blk_ph <= 2'd0;
      end
    endcase
  end
  wire spi_busy = sh_busy || sh_start || blk_busy || cpu_byte_go;

  // ============================================================================================ registers
  logic [31:0] time_us;
  logic [7:0]  us_div;
  logic        aux_busy;
  logic [31:0] io_q;
  logic        menu_req, mkey_v, btn_q, sram_dirty;
  logic [5:0]  mkey;
  always_ff @(posedge clk) begin
    cpu_byte_go <= 1'b0;
    blk_go <= 1'b0;
    sram_ld <= 1'b0;
    sram_st <= 1'b0;
    if (rst) begin
      spi_cs <= 1'b0; spi_fast <= 1'b0; mist_ack <= '0; mist_mounted <= '0; mist_readonly <= '0;
      mist_imgsize <= '0; aux_req <= 1'b0; aux_we <= 1'b0; aux_busy <= 1'b0; core_release <= 1'b0;
      time_us <= '0; us_div <= '0; blk_base <= '0; dbg_code <= '0; dbg_retries <= '0;
      osd_on <= 1'b0; menu_req <= 1'b0; mkey_v <= 1'b0; mkey <= '0; btn_q <= 1'b0; sram_dirty <= 1'b0;
      hdmi_audio <= 1'b1; midi_en <= 1'b0; turbo <= 1'b0;
    end else begin
      if (us_div == 8'(CLK_MHZ - 1)) begin us_div <= '0; time_us <= time_us + 32'd1; end
      else us_div <= us_div + 8'd1;
      // the SRAM access: request until acknowledged
      if (aux_req && aux_ack) begin aux_req <= 1'b0; aux_busy <= 1'b0; if (!aux_we) aux_wdat <= aux_rdat; end
      // the disk menu's requests and keys
      btn_q <= menu_btn;
      if (menu_kev) begin mkey_v <= 1'b1; mkey <= menu_key; end
      if (is_reg && (|mem_wmask)) case (mem_addr[7:2])
        6'h00: begin cpu_byte_tx <= mem_wdata[7:0]; cpu_byte_go <= 1'b1; end
        6'h01: begin spi_cs <= mem_wdata[0]; spi_fast <= mem_wdata[1]; end
        6'h02: begin blk_go_mode <= mem_wdata[1:0]; blk_go <= 1'b1; end
        6'h03: blk_base <= mem_wdata[13:0];
        6'h06: mist_ack <= mem_wdata[7:0];
        6'h07: begin mist_mounted <= mem_wdata[7:0]; mist_readonly <= mem_wdata[15:8]; end
        6'h08: mist_imgsize[31:0] <= mem_wdata;
        6'h09: mist_imgsize[63:32] <= mem_wdata;
        6'h0A: aux_addr <= mem_wdata[20:0];
        6'h0B: aux_wdat <= mem_wdata[15:0];
        6'h0C: if (!aux_busy) begin aux_we <= mem_wdata[0]; aux_req <= 1'b1; aux_busy <= 1'b1; end
        6'h0D: core_release <= mem_wdata[0];
        6'h0F: dbg_code <= mem_wdata[7:0];
        6'h11: dbg_retries <= mem_wdata[7:0];
        6'h12: osd_on <= mem_wdata[0];
        6'h15: begin sram_ld <= mem_wdata[0]; sram_st <= mem_wdata[1]; end
        6'h16: begin hdmi_audio <= mem_wdata[0]; midi_en <= mem_wdata[1]; turbo <= mem_wdata[2]; end
        default: ;
      endcase
      if (mem_rstrb && is_reg) case (mem_addr[7:2])
        6'h00: io_q <= {24'd0, sh_in};
        6'h01: io_q <= {23'd0, spi_busy, 6'd0, spi_fast, spi_cs};
        6'h02: io_q <= {31'd0, blk_busy || blk_go};
        6'h03: io_q <= {18'd0, blk_base};
        6'h04: io_q <= {16'd0, mist_wr, mist_rd};
        6'h05: io_q <= mist_lba;
        6'h06: io_q <= {24'd0, mist_ack};
        6'h07: io_q <= {16'd0, mist_readonly, mist_mounted};
        6'h08: io_q <= mist_imgsize[31:0];
        6'h09: io_q <= mist_imgsize[63:32];
        6'h0A: io_q <= {11'd0, aux_addr};
        6'h0B: io_q <= {16'd0, aux_wdat};
        6'h0C: io_q <= {31'd0, aux_busy};
        6'h0D: io_q <= {31'd0, core_release};
        6'h0E: io_q <= time_us;
        6'h0F: io_q <= {24'd0, dbg_code};
        6'h10: io_q <= {16'd0, blk_crc};
        6'h12: begin io_q <= {30'd0, menu_req, osd_on}; menu_req <= 1'b0; end
        6'h13: begin io_q <= {mkey_v, 25'd0, mkey}; if (!menu_kev) mkey_v <= 1'b0; end
        6'h14: io_q <= joy;
        6'h15: begin io_q <= {31'd0, sram_dirty}; sram_dirty <= 1'b0; end
        6'h16: io_q <= {29'd0, turbo, midi_en, hdmi_audio};
        default: io_q <= '0;
      endcase
      if (menu_kbd || (menu_btn && !btn_q)) menu_req <= 1'b1;   // after the read's clear: a new request wins
      if (sram_wr) sram_dirty <= 1'b1;
    end
  end
  logic rd_io;
  always_ff @(posedge clk) if (mem_rstrb) rd_io <= is_io;
  assign mem_rdata = rd_io ? io_q : ram_qa;
endmodule
