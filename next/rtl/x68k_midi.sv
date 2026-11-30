// X68000 for the Next: the MIDI board's controller (YM3802 "MCS", at EAFA00, interrupt vector from IVR), reduced to
// what games use for MIDI out. A SystemVerilog port of midiori v2's gateware (github.com/tdaede/midiori,
// gateware/midiori.py, CC0), which is tested with the games in its docs/GAMES.md. It replaces upstream's full em3802
// (1,389 LUTs on its own on the KS3's part), keeping em3802's name, generics and ports so X68K_top binds it unchanged.
//
// As midiori (its "Differences" list): MIDI out only (no MIDI IN / THRU, FIFO-Rx, FIFO-IRx), no SYNC, CLICK output,
// sequencer or GPIO; 31,250 bps 8N1 fixed. Implemented: the 16-byte transmit FIFO, break, transmitter idle and
// active sensing (0xFE after 80 ms idle), the interrupt controller (ISR / IER, the vector from IVR's offset and the
// lowest pending source), the general timer (ISR 7), the MIDI clock timer and click counter (ISR 1), transmit FIFO
// empty (ISR 6), the IC reset, and the constant reads midiori gives for the receive side and status registers.
// One difference: after an active-sensing byte, midiori's FIFO handshake can send the next byte twice or drop one;
// here the transmitter takes the 0xFE or the FIFO's head, one at a time.
//
// Registers (A3-A1 = ADDR, odd bytes): 0 IVR (r), 1 RGR (w: group in bits 3-0, bit 7 IC), 2 ISR (r), 3 ICR (w: clear
// ISR bits), 4-7 register (group * 16 + ADDR) of the selected group.
// Timing from the core's sys_ce (ce): sysclk kHz (10,000). midiori runs at 16 MHz: its 128 / 64-clock MIDI clock
// tick is 8 / 4 us, its 1,280,000-clock idle 80 ms.
module em3802 #(
  parameter int sysclk = 10000,         // kHz of ce
  parameter int oscm   = 1000,          // (unused: em3802's)
  parameter int oscf   = 614,
  parameter int rstlen = 32
) (
  input  logic [2:0] ADDR,
  input  logic [7:0] DATIN,
  output logic [7:0] DATOUT,
  input  logic       DATWR,
  input  logic       DATRD,
  output logic       INT,
  output logic [7:0] IVECT,
  input  logic       RxD,
  output logic       TxD,
  input  logic       RxF,
  output logic       TxF,
  output logic       SYNC,
  output logic       CLICK,
  output logic [7:0] GPOUT,
  input  logic [7:0] GPIN,
  output logic [7:0] GPOE,
  input  logic       gcountsft,
  input  logic       ccountsft,
  input  logic       mcountsft,
  input  logic       clk,
  input  logic       ce,
  input  logic       rstn
);
  localparam int BAUD_DIV = sysclk * 1000 / 31250;   // 320
  localparam int TICK8    = sysclk * 8 / 1000;       // 80: 8 us
  localparam int IDLE_LEN = sysclk * 80;             // 800,000: 80 ms

  assign TxF = 1'b0, SYNC = 1'b0, CLICK = 1'b0, GPOUT = 8'h00, GPOE = 8'h00;

  // ---------------------------------------------------------------- registers
  logic [3:0]  group_num;
  logic [7:0]  ier, isr;
  logic [2:0]  ivo;
  logic [3:0]  imr;
  logic        txe, brke, ase, clkm, txidl;
  logic [7:0]  gpt_lo, clock_lo;
  logic [15:0] gpt_reset, clock_reset;
  logic [13:0] gpt_cnt, clock_cnt;
  logic [6:0]  click_cnt, click_reset;

  // transmit FIFO, 16 bytes
  logic [7:0]  fifo [16];
  logic [3:0]  f_wr, f_rd;
  logic [4:0]  f_n;
  wire         txemp = (f_n == 5'd0);
  wire         txrdy = (f_n != 5'd16);
  wire  [7:0]  tsr   = {txemp, txrdy, 3'b000, txidl, 1'b0, 1'b0};   // TSR (0x54): bit 7 empty, 6 ready, 2 idle

  // the interrupt vector: IVR = {offset, source, 0}; source 8 = none, else the lowest pending enabled bit
  wire  [7:0]  pend = isr & ier;
  logic [3:0]  vec;
  always_comb begin
    vec = 4'd8;
    for (int i = 7; i >= 0; i--) if (pend[i]) vec = 4'(i);
  end
  wire  [7:0]  ivr = {ivo, vec, 1'b0};
  assign INT   = (pend != 8'd0);
  assign IVECT = ivr;

  wire  [7:0]  regnum = {group_num, 1'b0, ADDR};
  always_comb begin
    DATOUT = 8'h00;
    unique case (ADDR)
      3'd0: DATOUT = ivr;
      3'd2: DATOUT = isr;
      default:
        case (regnum)
          8'h34: DATOUT = 8'h04;
          8'h54: DATOUT = tsr;
          8'h64: DATOUT = 8'hA0;
          8'h96: DATOUT = 8'hFF;
          default: DATOUT = 8'h00;
        endcase
    endcase
  end

  // ---------------------------------------------------------------- the transmitter (31,250 bps 8N1)
  logic [8:0]  baud_cnt;
  wire         strobe = (baud_cnt == 9'd0);
  typedef enum logic [1:0] {T_IDLE, T_START, T_DATA, T_STOP} tstate_t;
  tstate_t     ts;
  logic [7:0]  t_sh;
  logic [2:0]  t_bit;
  logic        t_out;
  logic        fe_pend;                 // an active-sensing byte to send
  wire         t_take = ce && ts == T_IDLE && (fe_pend || !txemp);
  wire         t_pop  = t_take && !fe_pend;
  assign TxD = brke ? 1'b0 : t_out;

  // ---------------------------------------------------------------- the CPU's writes (once per bus cycle)
  logic        wr_q;
  wire         wr = ce && DATWR && !wr_q;
  wire         f_push = wr && ADDR != 3'd1 && ADDR != 3'd3 && regnum == 8'h56 && txrdy;

  logic [6:0]  tick_cnt;
  wire         tick = ce && (clkm ? (tick_cnt == 7'd0) : (tick_cnt == 7'd0 || tick_cnt == 7'(TICK8 / 2)));
  logic [19:0] idle_cnt;
  logic        empty_q;

  always_ff @(posedge clk) begin
    if (ce) wr_q <= DATWR;
    if (!rstn) begin
      group_num <= '0; ier <= '0; isr <= '0; ivo <= '0; imr <= '0; txe <= 1'b0; brke <= 1'b0; ase <= 1'b0;
      clkm <= 1'b0; txidl <= 1'b0; gpt_lo <= '0; gpt_reset <= '0; gpt_cnt <= '0; clock_lo <= '0;
      clock_reset <= '0; clock_cnt <= '0; click_cnt <= '0; click_reset <= '0;
      f_wr <= '0; f_rd <= '0; f_n <= '0; ts <= T_IDLE; t_out <= 1'b1; baud_cnt <= '0; fe_pend <= 1'b0;
      tick_cnt <= '0; idle_cnt <= '0; empty_q <= 1'b1;
    end else begin
      // FIFO
      if (f_push) begin fifo[f_wr] <= DATIN; f_wr <= f_wr + 4'd1; end
      if (t_pop) f_rd <= f_rd + 4'd1;
      f_n <= f_n + (f_push ? 5'd1 : 5'd0) - (t_pop ? 5'd1 : 5'd0);

      if (ce) begin
        // transmitter: a free-running bit clock, restarted when a byte is taken
        baud_cnt <= (baud_cnt == 9'd0) ? 9'(BAUD_DIV - 1) : baud_cnt - 9'd1;
        unique case (ts)
          T_IDLE:  if (t_take) begin
                     baud_cnt <= 9'(BAUD_DIV - 1); t_sh <= fe_pend ? 8'hFE : fifo[f_rd]; fe_pend <= 1'b0; ts <= T_START;
                   end else t_out <= 1'b1;
          T_START: if (strobe) begin t_out <= 1'b0; t_bit <= '0; ts <= T_DATA; end
          T_DATA:  if (strobe) begin
                     t_out <= t_sh[0]; t_sh <= {1'b0, t_sh[7:1]}; t_bit <= t_bit + 3'd1;
                     if (t_bit == 3'd7) ts <= T_STOP;
                   end
          T_STOP:  if (strobe) begin t_out <= 1'b1; ts <= T_IDLE; end
        endcase

        // transmitter idle (80 ms with the FIFO empty and the transmitter enabled): TSR bit 2, active sensing
        if (idle_cnt >= 20'(IDLE_LEN)) begin idle_cnt <= '0; txidl <= 1'b1; if (ase) fe_pend <= 1'b1; end
        else if (!txemp || !txe) idle_cnt <= '0;
        else idle_cnt <= idle_cnt + 20'd1;

        // FIFO empty: ISR 6 set when it empties, cleared when it fills
        empty_q <= txemp;
        if (!empty_q && txemp) isr[6] <= 1'b1;
        if (empty_q && !txemp) isr[6] <= 1'b0;

        // MIDI clock tick: 8 us (CLKM 1) or 4 us
        tick_cnt <= (tick_cnt == 7'(TICK8 - 1)) ? 7'd0 : tick_cnt + 7'd1;
      end

      // timers (midiori's behaviour, including a reload value of 0 or 1 meaning "stopped": the counter wraps)
      if (tick) begin
        if (gpt_cnt == 0 && gpt_reset > 1) begin gpt_cnt <= gpt_reset[13:0]; isr[7] <= 1'b1; end
        else gpt_cnt <= gpt_cnt - 14'd1;
        if (clock_cnt == 0 && clock_reset > 1) begin
          clock_cnt <= clock_reset[13:0];
          if (imr[3]) isr[1] <= 1'b1;
        end else clock_cnt <= clock_cnt - 14'd1;
        if (clock_cnt == 0) begin
          if (click_cnt == 1 && click_reset > 0) begin click_cnt <= click_reset; if (!imr[3]) isr[1] <= 1'b1; end
          else click_cnt <= click_cnt - 7'd1;
        end
      end

      // the CPU's writes
      if (wr) begin
        unique case (ADDR)
          3'd1: begin
            group_num <= DATIN[3:0];
            if (DATIN[7]) begin                                   // IC: the reset (midiori's set)
              group_num <= '0; clkm <= 1'b0; ivo <= '0; ier <= '0; isr <= '0; txe <= 1'b0; brke <= 1'b0;
              ase <= 1'b0; gpt_cnt <= '0; gpt_lo <= '0; gpt_reset <= '0; clock_cnt <= '0; clock_lo <= '0;
              clock_reset <= '0;
            end
          end
          3'd3: isr <= isr & ~DATIN;
          default:
            case (regnum)
              8'h04: ivo <= DATIN[7:5];
              8'h05: imr <= DATIN[3:0];
              8'h06: ier <= DATIN;
              8'h14: ase <= DATIN[5];
              8'h55: begin txe <= DATIN[0]; if (DATIN[2]) txidl <= 1'b0; brke <= DATIN[3]; end
              8'h56: isr[6] <= 1'b0;                              // (the byte: f_push above)
              8'h66: clkm <= DATIN[1];
              8'h67: begin click_reset <= DATIN[6:0]; if (DATIN[7]) click_cnt <= DATIN[6:0]; end
              8'h84: gpt_lo <= DATIN;
              8'h85: begin gpt_reset <= {2'b00, DATIN[5:0], gpt_lo}; if (DATIN[7]) gpt_cnt <= {DATIN[5:0], gpt_lo}; end
              8'h86: clock_lo <= DATIN;
              8'h87: begin
                clock_reset <= {2'b00, DATIN[5:0], clock_lo};
                if (DATIN[7]) clock_cnt <= {DATIN[5:0], clock_lo};
              end
              default: ;
            endcase
        endcase
      end
    end
  end
endmodule
