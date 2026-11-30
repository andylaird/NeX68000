// Behavioural stand-in for Intel's altsyncram, written so Vivado infers block RAM, distributed RAM or ROM from it
// (the coding follows UG901's true-dual-port and asymmetric-RAM templates). Compile into library "altera_mf"; the
// VHDL component in altera_mf_components.vhd binds to it.
//
// What is modelled, which is everything the MiSTer X68000 core uses:
//   - operation_mode ROM, SINGLE_PORT, DUAL_PORT (A writes, B reads) and BIDIR_DUAL_PORT (both read and write).
//   - Registered inputs on both ports; port B on clock0 or clock1 as address_reg_b says.
//   - Outputs unregistered (data the clock after the address) or registered by outdata_reg_a/b (one clock more).
//   - Different widths on A and B, when one is a power-of-two multiple of the other. The array is kept at the
//     wider width; the wide word's lowest bits are the narrow port's lowest address, as in altsyncram.
//   - Byte enables on the wide port, one per narrow lane (width_byteena = 1, or = wide width / narrow width).
//   - init_file, through the map in altsyncram_initmap.svh, made by tools/prepare.py from the core's .mif/.hex.
// What is not: clock enables, rden, asynchronous clears, and the read-during-write modes (reads here return the
// old data). None of these changes how much logic the design needs, which is what this model is for.
module altsyncram #(
  parameter address_aclr_a                     = "NONE",
  parameter address_aclr_b                     = "NONE",
  parameter address_reg_b                      = "CLOCK1",
  parameter integer byte_size                  = 8,
  parameter byteena_reg_b                      = "CLOCK1",
  parameter clock_enable_core_a                = "USE_INPUT_CLKEN",
  parameter clock_enable_core_b                = "USE_INPUT_CLKEN",
  parameter clock_enable_input_a               = "NORMAL",
  parameter clock_enable_input_b               = "NORMAL",
  parameter clock_enable_output_a              = "NORMAL",
  parameter clock_enable_output_b              = "NORMAL",
  parameter indata_reg_b                       = "CLOCK1",
  parameter init_file                          = "UNUSED",
  parameter init_file_layout                   = "PORT_A",
  parameter intended_device_family             = "Cyclone V",
  parameter lpm_hint                           = "UNUSED",
  parameter lpm_type                           = "altsyncram",
  parameter integer numwords_a                 = 0,
  parameter integer numwords_b                 = 0,
  parameter operation_mode                     = "BIDIR_DUAL_PORT",
  parameter outdata_aclr_a                     = "NONE",
  parameter outdata_aclr_b                     = "NONE",
  parameter outdata_reg_a                      = "UNREGISTERED",
  parameter outdata_reg_b                      = "UNREGISTERED",
  parameter power_up_uninitialized             = "FALSE",
  parameter ram_block_type                     = "AUTO",
  parameter rdcontrol_reg_b                    = "CLOCK1",
  parameter read_during_write_mode_mixed_ports = "DONT_CARE",
  parameter read_during_write_mode_port_a      = "NEW_DATA_NO_NBE_READ",
  parameter read_during_write_mode_port_b      = "NEW_DATA_NO_NBE_READ",
  parameter integer width_a                    = 8,
  parameter integer width_b                    = 8,
  parameter integer width_byteena_a            = 1,
  parameter integer width_byteena_b            = 1,
  parameter integer widthad_a                  = 8,
  parameter integer widthad_b                  = 8,
  parameter wrcontrol_wraddress_reg_b          = "CLOCK1"
) (
  input  wire [widthad_a-1:0]       address_a,
  input  wire [widthad_b-1:0]       address_b,
  input  wire [width_byteena_a-1:0] byteena_a,
  input  wire [width_byteena_b-1:0] byteena_b,
  input  wire                       clock0,
  input  wire                       clock1,
  input  wire                       clocken0,
  input  wire                       clocken1,
  input  wire [width_a-1:0]         data_a,
  input  wire [width_b-1:0]         data_b,
  input  wire                       rden_a,
  input  wire                       rden_b,
  input  wire                       wren_a,
  input  wire                       wren_b,
  output wire [width_a-1:0]         q_a,
  output wire [width_b-1:0]         q_b
);
  `include "altsyncram_initmap.svh"   // INIT_MEM (a .mem path) and HAS_INIT, looked up from init_file

  localparam integer HAS_B  = (operation_mode == "DUAL_PORT") || (operation_mode == "BIDIR_DUAL_PORT");
  localparam integer B_WR   = (operation_mode == "BIDIR_DUAL_PORT");
  localparam integer A_WR   = (operation_mode != "ROM");
  localparam integer B_CLK1 = (address_reg_b == "CLOCK1");

  // The array is kept at the wider port's width W, as RW lanes of the narrow width WN (UG901's byte-write
  // true-dual-port template, which Vivado maps to block RAM with per-lane write enables). The wide port writes the
  // lanes its byte enables select; a narrow port writes the one lane its low address bits select, and its read
  // picks that lane out of the word.
  localparam integer W   = (HAS_B && width_b > width_a) ? width_b : width_a;
  localparam integer WN  = (HAS_B && width_b < width_a) ? width_b : width_a;
  localparam integer RW  = W / WN;
  localparam integer LRW = (RW > 1) ? $clog2(RW) : 1;
  localparam integer A_WIDE = (width_a == W);
  localparam integer B_WIDE = (width_b == W);
  localparam integer DA  = (numwords_a != 0) ? numwords_a : (1 << widthad_a);
  localparam integer DB  = (numwords_b != 0) ? numwords_b : (1 << widthad_b);
  localparam integer DWA = A_WIDE ? DA : DA / RW;
  localparam integer DWB = !HAS_B ? 0 : B_WIDE ? DB : DB / RW;
  localparam integer DW  = (DWB > DWA) ? DWB : DWA;

  generate
    if (RW * WN != W || (1 << $clog2(RW)) != RW)
      $fatal(1, "altsyncram: port widths %0d and %0d are not a power-of-two ratio", width_a, width_b);
    if (width_byteena_a != 1 && !(A_WIDE && width_byteena_a == RW))
      $fatal(1, "altsyncram: width_byteena_a %0d is not supported (width_a %0d)", width_byteena_a, width_a);
    if (HAS_B && width_byteena_b != 1 && !(B_WIDE && width_byteena_b == RW))
      $fatal(1, "altsyncram: width_byteena_b %0d is not supported (width_b %0d)", width_byteena_b, width_b);
  endgenerate

  // Intel's ram_block_type as Vivado's ram_style (as Xilinx's XPM memories set it, from a parameter): MLAB =
  // distributed RAM; M4K / M9K / M10K / M20K = block RAM; AUTO (the default) = Vivado's choice
  localparam RAM_STYLE = (ram_block_type == "MLAB") ? "distributed" :
                         (ram_block_type == "M4K" || ram_block_type == "M9K" || ram_block_type == "M10K" ||
                          ram_block_type == "M20K") ? "block" : "auto";
  (* ram_style = RAM_STYLE *) reg [W-1:0] mem [0:DW-1];

  generate
    if (HAS_INIT) begin : g_init
      initial $readmemh(INIT_MEM, mem);   // one word of the array's width W per line
    end
  endgenerate

  // Per-port word address, lane write enables, and write data placed in every lane.
  function automatic [RW-1:0] lane_we(input integer wide, input [LRW-1:0] lane, input [RW-1:0] be);
    integer j;
    for (j = 0; j < RW; j = j + 1) lane_we[j] = wide ? be[j] : (lane == j);
  endfunction

  // ---- Port A, clock0 -------------------------------------------------------------------------------------------
  wire [widthad_a-1:0] wa_a  = A_WIDE ? address_a : (address_a >> LRW);
  wire [LRW-1:0]       la_a  = A_WIDE ? '0 : address_a[LRW-1:0];
  wire [RW-1:0]        be_a  = (width_byteena_a == 1) ? {RW{byteena_a[0]}} : byteena_a;
  wire [RW-1:0]        we_a  = (A_WR && wren_a) ? lane_we(A_WIDE, la_a, be_a) : '0;
  wire [W-1:0]         din_a = A_WIDE ? data_a : {RW{data_a[WN-1:0]}};
  reg  [W-1:0]         qa_w;
  reg  [LRW-1:0]       la_q;
  integer ia;
  always @(posedge clock0) begin
    for (ia = 0; ia < RW; ia = ia + 1)
      if (we_a[ia]) mem[wa_a][ia*WN +: WN] <= din_a[ia*WN +: WN];
    qa_w <= mem[wa_a];
    la_q <= la_a;
  end
  wire [width_a-1:0] qa_r = A_WIDE ? qa_w : qa_w[la_q*WN +: WN];

  generate
    if (outdata_reg_a == "UNREGISTERED") begin : g_qa
      assign q_a = qa_r;
    end else begin : g_qa_reg
      reg [width_a-1:0] qa_o;
      if (outdata_reg_a == "CLOCK1") begin : g1 always @(posedge clock1) qa_o <= qa_r; end
      else                           begin : g0 always @(posedge clock0) qa_o <= qa_r; end
      assign q_a = qa_o;
    end
  endgenerate

  // ---- Port B, clock0 or clock1 ---------------------------------------------------------------------------------
  generate
    if (HAS_B) begin : g_b
      wire clkb = B_CLK1 ? clock1 : clock0;
      wire [widthad_b-1:0] wa_b  = B_WIDE ? address_b : (address_b >> LRW);
      wire [LRW-1:0]       la_b  = B_WIDE ? '0 : address_b[LRW-1:0];
      wire [RW-1:0]        be_b  = (width_byteena_b == 1) ? {RW{byteena_b[0]}} : byteena_b;
      wire [RW-1:0]        we_b  = (B_WR && wren_b) ? lane_we(B_WIDE, la_b, be_b) : '0;
      wire [W-1:0]         din_b = B_WIDE ? data_b : {RW{data_b[WN-1:0]}};
      reg  [W-1:0]         qb_w;
      reg  [LRW-1:0]       lb_q;
      integer ib;
      always @(posedge clkb) begin
        for (ib = 0; ib < RW; ib = ib + 1)
          if (we_b[ib]) mem[wa_b][ib*WN +: WN] <= din_b[ib*WN +: WN];
        qb_w <= mem[wa_b];
        lb_q <= la_b;
      end
      wire [width_b-1:0] qb_r = B_WIDE ? qb_w : qb_w[lb_q*WN +: WN];

      if (outdata_reg_b == "UNREGISTERED") begin : g_qb
        assign q_b = qb_r;
      end else begin : g_qb_reg
        reg [width_b-1:0] qb_o;
        if (outdata_reg_b == "CLOCK0") begin : g0 always @(posedge clock0) qb_o <= qb_r; end
        else                           begin : g1 always @(posedge clock1) qb_o <= qb_r; end
        assign q_b = qb_o;
      end
    end else begin : g_nob
      assign q_b = '0;
    end
  endgenerate
endmodule
