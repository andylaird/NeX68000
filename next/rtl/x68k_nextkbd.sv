// The Next's built-in keyboard as an X68000 keyboard: scans the 8 x 7 matrix and sends X68000 key codes into the
// core's keyboard converter (KBCONV's xkb_* input, next/tools/patch_kbconv.py), alongside a PS/2 keyboard.
//
// Layout (docs/x68000-next-keyboard.md):
//   plain      letters, digits, ENTER, SPACE, cursors as themselves; ; " , . as those characters; CAPS SHIFT = SHIFT,
//              GRAPH = CTRL, BREAK = ESC, DELETE = BS, EDIT = TAB, CAPS LOCK = CAPS, TRUE VIDEO = XF1,
//              INV VIDEO = XF2
//   SYMBOL     the symbol on the keycap (Sym+Z ':', Sym+X '¥', ...); the keyword keys give their bracket symbols
//   EXTEND     1-0 F1-F10, Q-T XF1-XF5, O/P OPT.1/OPT.2, cursors ROLL UP/ROLL DOWN/HOME/CLR, DELETE DEL, EDIT INS,
//              BREAK BREAK, U UNDO, H HELP, C COPY, K kana, X hiragana, Z zenkaku, A romaji, S kigou, D touroku,
//              F code input, ENTER keypad ENTER, CAPS LOCK keypad mode on/off
//   EXTEND + SYMBOL + 1-4 / 5-8   joystick port 1 / 2 mode: 2-button, Mega Drive 3, Magical 6, Capcom 6
//   keypad mode  digits, ENTER, '.' ',' and Sym + K J B V L M N (+ - * / = . ,) send the numeric keypad's keys
//   EXTEND + SYMBOL + D   the disk menu (x68k_disk; while it is open, key presses go to it)
//
// The characters follow the X68000's (JIS) layout: where a character needs SHIFT the other way from CAPS SHIFT,
// SHIFT is pressed or released around the key and put back when it is released.
//
// Scanning as the Next core (and NX32's sn_input): one row at a time pulled low, the 7 columns read back, low
// = pressed. Next key numbers: row x 5 + column for columns 0-4, 40 + row x 2 + column - 5 for the extra keys.
// The matrix is accepted every SAMPLE_SCANS scans (about 6.6 ms), which hides contact bounce. Changes go out one
// key at a time: releases first, then modifier releases, modifier presses, other presses.
//
// Auto-repeat: the last key pressed repeats (its make code sent again) after the delay and at the interval the
// X68000 set (xkb_rep: 200 + 100 n ms, xkb_int: 30 + 5 n^2 ms), except the modifiers and the lock keys.
module x68k_nextkbd #(
  parameter int CLK_KHZ      = 40_000,
  parameter int ROW_CLOCKS   = 1024,     // 25.6 us per row at 40 MHz
  parameter int SAMPLE_SCANS = 32
) (
  input  logic       clk,
  input  logic       rst,
  output logic [7:0] key_row_n,          // 0 = drive this row low, 1 = leave it floating
  input  logic [6:0] key_col_n,          // 0 = the key in the driven row and this column is down
  output logic       xkb_req,
  output logic [7:0] xkb_code,           // {break, X68000 key code}
  input  logic       xkb_ack,
  input  logic [3:0] xkb_rep,
  input  logic [3:0] xkb_int,
  output logic [1:0] joy_mode0 = '0,
  output logic [1:0] joy_mode1 = '0,
  output logic       kp_mode = 1'b0,
  output logic [7:0] dbg_last = '0,       // the last code sent
  // the disk menu: while menu_active, key presses go to the menu (menu_kev, menu_key = the Next key number), not to
  // the X68000 (releases still do, so nothing sticks); EXTEND + SYMBOL + D asks for the menu (menu_kbd)
  input  logic       menu_active,
  output logic       menu_kbd = 1'b0,
  output logic       menu_kev = 1'b0,
  output logic [5:0] menu_key = '0
);
  // ------------------------------------------------------------------ scanner
  logic [6:0]  col_s1, col_s2;
  logic [2:0]  row = '0;
  logic [$clog2(ROW_CLOCKS)-1:0] row_cnt = '0;
  logic [55:0] work, raw = '0, mat = '0;
  logic        scan_done = 1'b0;
  logic [$clog2(SAMPLE_SCANS)-1:0] scans = '0;

  assign key_row_n = ~(8'd1 << row);

  always_ff @(posedge clk) begin
    col_s1    <= key_col_n;
    col_s2    <= col_s1;
    scan_done <= 1'b0;
    if (rst) begin
      row <= '0; row_cnt <= '0; raw <= '0; mat <= '0; scans <= '0;
    end else begin
      row_cnt <= row_cnt + 1'b1;
      if (row_cnt == ROW_CLOCKS - 1) begin
        for (int c = 0; c < 5; c++) work[row * 5 + c] <= !col_s2[c];
        work[40 + row * 2]     <= !col_s2[5];
        work[40 + row * 2 + 1] <= !col_s2[6];
        row <= row + 1'b1;
        if (row == 3'd7) scan_done <= 1'b1;
      end
      if (scan_done) begin
        raw   <= work;
        scans <= scans + 1'b1;
        if (scans == SAMPLE_SCANS - 1) mat <= raw;
      end
    end
  end

  // ------------------------------------------------------------------ key map
  localparam logic [6:0] NONE = 7'h7F;
  localparam logic [6:0] K_SHIFT = 7'h70;
  localparam logic [1:0] ANY = 2'b00, OFF = 2'b10, ON = 2'b11;   // SHIFT as CAPS SHIFT has it, forced off, on
  localparam int K_CAPS = 0, K_D = 7, K_SYM = 36, K_EXT = 40, K_CAPSLOCK = 42, K_GRAPH = 43;

  // {found, shift, code}
  function automatic logic [9:0] f(input logic [1:0] sh, input logic [6:0] c);
    return {1'b1, sh, c};
  endfunction

  function automatic logic [9:0] map_plain(input logic [5:0] k);
    unique case (k)
      6'd0:  return f(ANY, 7'h70);   // CAPS SHIFT: SHIFT
      6'd1:  return f(ANY, 7'h2A);   // Z
      6'd2:  return f(ANY, 7'h2B);   // X
      6'd3:  return f(ANY, 7'h2C);   // C
      6'd4:  return f(ANY, 7'h2D);   // V
      6'd5:  return f(ANY, 7'h1E);   // A
      6'd6:  return f(ANY, 7'h1F);   // S
      6'd7:  return f(ANY, 7'h20);   // D
      6'd8:  return f(ANY, 7'h21);   // F
      6'd9:  return f(ANY, 7'h22);   // G
      6'd10: return f(ANY, 7'h11);   // Q
      6'd11: return f(ANY, 7'h12);   // W
      6'd12: return f(ANY, 7'h13);   // E
      6'd13: return f(ANY, 7'h14);   // R
      6'd14: return f(ANY, 7'h15);   // T
      6'd15: return f(ANY, 7'h02);   // 1
      6'd16: return f(ANY, 7'h03);   // 2
      6'd17: return f(ANY, 7'h04);   // 3
      6'd18: return f(ANY, 7'h05);   // 4
      6'd19: return f(ANY, 7'h06);   // 5
      6'd20: return f(ANY, 7'h0B);   // 0
      6'd21: return f(ANY, 7'h0A);   // 9
      6'd22: return f(ANY, 7'h09);   // 8
      6'd23: return f(ANY, 7'h08);   // 7
      6'd24: return f(ANY, 7'h07);   // 6
      6'd25: return f(ANY, 7'h1A);   // P
      6'd26: return f(ANY, 7'h19);   // O
      6'd27: return f(ANY, 7'h18);   // I
      6'd28: return f(ANY, 7'h17);   // U
      6'd29: return f(ANY, 7'h16);   // Y
      6'd30: return f(ANY, 7'h1D);   // ENTER: RETURN
      6'd31: return f(ANY, 7'h26);   // L
      6'd32: return f(ANY, 7'h25);   // K
      6'd33: return f(ANY, 7'h24);   // J
      6'd34: return f(ANY, 7'h23);   // H
      6'd35: return f(ANY, 7'h35);   // SPACE
      6'd37: return f(ANY, 7'h30);   // M
      6'd38: return f(ANY, 7'h2F);   // N
      6'd39: return f(ANY, 7'h2E);   // B
      6'd41: return f(ANY, 7'h3C);   // UP
      6'd42: return f(ANY, 7'h5D);   // CAPS LOCK: CAPS
      6'd43: return f(ANY, 7'h71);   // GRAPH: CTRL
      6'd44: return f(ANY, 7'h55);   // TRUE VIDEO: XF1
      6'd45: return f(ANY, 7'h56);   // INV VIDEO: XF2
      6'd46: return f(ANY, 7'h01);   // BREAK: ESC
      6'd47: return f(ANY, 7'h10);   // EDIT: TAB
      6'd48: return f(OFF, 7'h27);   // ;
      6'd49: return f(ON,  7'h03);   // "  (SHIFT 2)
      6'd50: return f(OFF, 7'h31);   // ,
      6'd51: return f(OFF, 7'h32);   // .
      6'd52: return f(ANY, 7'h0F);   // DELETE: BS
      6'd53: return f(ANY, 7'h3D);   // RIGHT
      6'd54: return f(ANY, 7'h3B);   // LEFT
      6'd55: return f(ANY, 7'h3E);   // DOWN
      default: return f(ANY, NONE);  // SYMBOL SHIFT, EXTEND
    endcase
  endfunction

  // SYMBOL SHIFT + key: the character on the keycap, on the X68000's layout ('found' = 0: as plain)
  function automatic logic [9:0] map_sym(input logic [5:0] k);
    unique case (k)
      6'd15: return f(ON,  7'h02);   // !
      6'd16: return f(OFF, 7'h1B);   // @
      6'd17: return f(ON,  7'h04);   // #
      6'd18: return f(ON,  7'h05);   // $
      6'd19: return f(ON,  7'h06);   // %
      6'd24: return f(ON,  7'h07);   // &
      6'd23: return f(ON,  7'h08);   // '
      6'd22: return f(ON,  7'h09);   // (
      6'd21: return f(ON,  7'h0A);   // )
      6'd20: return f(ON,  7'h34);   // _
      6'd10, 6'd11, 6'd12: return f(ANY, NONE);   // <= <> >=
      6'd13: return f(ON,  7'h31);   // <
      6'd14: return f(ON,  7'h32);   // >
      6'd29: return f(OFF, 7'h1C);   // [
      6'd28: return f(OFF, 7'h29);   // ]
      6'd27: return f(OFF, 7'h1B);   // @ (AT)
      6'd26: return f(OFF, 7'h27);   // ;
      6'd25: return f(ON,  7'h03);   // "
      6'd5:  return f(ON,  7'h0D);   // ~
      6'd6:  return f(ON,  7'h0E);   // |
      6'd7:  return f(OFF, 7'h0E);   // \ (the X68000's ¥)
      6'd8:  return f(ON,  7'h1C);   // {
      6'd9:  return f(ON,  7'h29);   // }
      6'd34: return f(OFF, 7'h0D);   // ^
      6'd33: return f(OFF, 7'h0C);   // -
      6'd32: return f(ON,  7'h27);   // +
      6'd31: return f(ON,  7'h0C);   // =
      6'd1:  return f(OFF, 7'h28);   // :
      6'd2:  return f(OFF, 7'h0E);   // £: ¥
      6'd3:  return f(ON,  7'h33);   // ?
      6'd4:  return f(OFF, 7'h33);   // /
      6'd39: return f(ON,  7'h28);   // *
      6'd38: return f(OFF, 7'h31);   // ,
      6'd37: return f(OFF, 7'h32);   // .
      default: return '0;
    endcase
  endfunction

  function automatic logic [9:0] map_ext(input logic [5:0] k);
    unique case (k)
      6'd15: return f(ANY, 7'h63);   // F1
      6'd16: return f(ANY, 7'h64);
      6'd17: return f(ANY, 7'h65);
      6'd18: return f(ANY, 7'h66);
      6'd19: return f(ANY, 7'h67);   // F5
      6'd24: return f(ANY, 7'h68);   // F6
      6'd23: return f(ANY, 7'h69);
      6'd22: return f(ANY, 7'h6A);
      6'd21: return f(ANY, 7'h6B);
      6'd20: return f(ANY, 7'h6C);   // F10
      6'd10: return f(ANY, 7'h55);   // XF1
      6'd11: return f(ANY, 7'h56);
      6'd12: return f(ANY, 7'h57);
      6'd13: return f(ANY, 7'h58);
      6'd14: return f(ANY, 7'h59);   // XF5
      6'd26: return f(ANY, 7'h72);   // OPT.1
      6'd25: return f(ANY, 7'h73);   // OPT.2
      6'd41: return f(ANY, 7'h38);   // ROLL UP
      6'd55: return f(ANY, 7'h39);   // ROLL DOWN
      6'd54: return f(ANY, 7'h36);   // HOME
      6'd53: return f(ANY, 7'h3F);   // CLR
      6'd52: return f(ANY, 7'h37);   // DEL
      6'd47: return f(ANY, 7'h5E);   // INS
      6'd46: return f(ANY, 7'h61);   // BREAK
      6'd28: return f(ANY, 7'h3A);   // UNDO
      6'd34: return f(ANY, 7'h54);   // HELP
      6'd3:  return f(ANY, 7'h62);   // COPY
      6'd32: return f(ANY, 7'h5A);   // kana
      6'd2:  return f(ANY, 7'h5F);   // hiragana
      6'd1:  return f(ANY, 7'h60);   // zenkaku
      6'd5:  return f(ANY, 7'h5B);   // romaji
      6'd6:  return f(ANY, 7'h52);   // kigou
      6'd7:  return f(ANY, 7'h53);   // touroku
      6'd8:  return f(ANY, 7'h5C);   // code input
      6'd30: return f(ANY, 7'h4E);   // keypad ENTER
      default: return '0;
    endcase
  endfunction

  // keypad mode (not with EXTEND): the numeric keypad's keys
  function automatic logic [9:0] map_kp(input logic [5:0] k, input logic sym);
    unique case (k)
      6'd20: return f(ANY, 7'h4F);   // 0
      6'd15: return f(ANY, 7'h4B);   // 1
      6'd16: return f(ANY, 7'h4C);
      6'd17: return f(ANY, 7'h4D);
      6'd18: return f(ANY, 7'h47);   // 4
      6'd19: return f(ANY, 7'h48);
      6'd24: return f(ANY, 7'h49);
      6'd23: return f(ANY, 7'h43);   // 7
      6'd22: return f(ANY, 7'h44);
      6'd21: return f(ANY, 7'h45);   // 9
      6'd30: return f(ANY, 7'h4E);   // ENTER
      6'd51: return f(ANY, 7'h51);   // .
      6'd50: return f(ANY, 7'h50);   // ,
      6'd32: return sym ? f(ANY, 7'h46) : '0;   // +
      6'd33: return sym ? f(ANY, 7'h42) : '0;   // -
      6'd39: return sym ? f(ANY, 7'h41) : '0;   // *
      6'd4:  return sym ? f(ANY, 7'h40) : '0;   // /
      6'd31: return sym ? f(ANY, 7'h4A) : '0;   // =
      6'd37: return sym ? f(ANY, 7'h51) : '0;   // .
      6'd38: return sym ? f(ANY, 7'h50) : '0;   // ,
      default: return '0;
    endcase
  endfunction

  // the digit 1-8 on key k (for EXTEND + SYMBOL + digit), 0 if none
  function automatic logic [3:0] digit18(input logic [5:0] k);
    unique case (k)
      6'd15: return 4'd1;
      6'd16: return 4'd2;
      6'd17: return 4'd3;
      6'd18: return 4'd4;
      6'd19: return 4'd5;
      6'd24: return 4'd6;
      6'd23: return 4'd7;
      6'd22: return 4'd8;
      default: return 4'd0;
    endcase
  endfunction

  // not repeated: SHIFT, CTRL, OPT.1, OPT.2 (70-73) and the lock keys (kana, romaji, code input, CAPS, INS,
  // hiragana, zenkaku: 5A-60)
  function automatic logic repeats(input logic [6:0] c);
    return !((c >= 7'h70 && c <= 7'h73) || (c >= 7'h5A && c <= 7'h60));
  endfunction

  // ------------------------------------------------------------------ events
  localparam logic [55:0] MODS = (56'd1 << K_CAPS) | (56'd1 << K_SYM) | (56'd1 << K_EXT) | (56'd1 << K_GRAPH);
  localparam logic [5:0]  NOKEY = 6'h3F;

  logic [55:0] held = '0;
  logic        walking = 1'b0;
  logic [5:0]  k = '0;
  logic [1:0]  pass = '0;
  logic        l_sym = 1'b0, l_ext = 1'b0, real_shift = 1'b0, sent_shift = 1'b0;
  logic [5:0]  ov_k = NOKEY;                 // the key that forced SHIFT away from CAPS SHIFT
  logic [7:0]  rec [0:63];                   // per key: {sent, the code its make sent}
  initial for (int i = 0; i < 64; i++) rec[i] = '0;

  logic [7:0]  q0 = '0, q1 = '0;             // codes waiting to go out
  logic [1:0]  q_n = '0;

  // repeat
  logic [$clog2(CLK_KHZ)-1:0] ms_div = '0;
  logic        ms_tick = 1'b0;
  logic        rep_on = 1'b0, rep_first = 1'b0, rep_due = 1'b0;
  logic [5:0]  rep_k = NOKEY;
  logic [6:0]  rep_code = '0;
  logic [10:0] rep_ms = '0;
  wire  [10:0] rep_delay = 11'd200 + 11'(xkb_rep) * 11'd100;
  wire  [10:0] rep_ival  = 11'd30 + 11'(xkb_int) * 11'(xkb_int) * 11'd5;

  wire  [9:0]  m_sym = map_sym(k);
  wire  [9:0]  m_ext = map_ext(k);
  wire  [9:0]  m_kp  = map_kp(k, l_sym);
  wire  [9:0]  m_pl  = map_plain(k);
  wire  [9:0]  m     = (k == 6'(K_GRAPH)) ? m_pl :
                       l_ext ? (m_ext[9] ? m_ext : m_pl) :
                       (kp_mode && m_kp[9]) ? m_kp :
                       l_sym ? (m_sym[9] ? m_sym : m_pl) : m_pl;
  wire  [3:0]  dig   = digit18(k);
  wire  [7:0]  rec_k = rec[k];

  always_ff @(posedge clk) begin
    logic [7:0] e [0:1];
    logic [1:0] ne;
    logic       press, now, desired;
    ne = '0;
    e[0] = '0;
    e[1] = '0;

    ms_tick  <= 1'b0;
    menu_kbd <= 1'b0;
    menu_kev <= 1'b0;
    ms_div  <= ms_div + 1'b1;
    if (ms_div == CLK_KHZ - 1) begin
      ms_div  <= '0;
      ms_tick <= 1'b1;
    end

    if (rst) begin
      held <= '0; walking <= 1'b0; l_sym <= 1'b0; l_ext <= 1'b0; real_shift <= 1'b0; sent_shift <= 1'b0;
      ov_k <= NOKEY; q_n <= '0; xkb_req <= 1'b0; rep_on <= 1'b0; rep_due <= 1'b0; rep_k <= NOKEY;
      kp_mode <= 1'b0; joy_mode0 <= '0; joy_mode1 <= '0;
    end else begin
      // ---- output: one code at a time, four-phase handshake with KBCONV
      if (xkb_req && xkb_ack) begin
        xkb_req <= 1'b0;
        q0      <= q1;
        q_n     <= q_n - 1'b1;
      end else if (!xkb_req && !xkb_ack && q_n != 0) begin
        xkb_code <= q0;
        xkb_req  <= 1'b1;
        dbg_last <= q0;
      end

      // ---- repeat timing (none while the menu is open)
      if (menu_active) begin rep_on <= 1'b0; rep_due <= 1'b0; end
      if (rep_on && ms_tick && !rep_due) begin
        rep_ms <= rep_ms + 1'b1;
        if (rep_ms + 1'b1 >= (rep_first ? rep_delay : rep_ival)) rep_due <= 1'b1;
      end

      // ---- key changes
      if (!walking && mat != held) begin
        walking <= 1'b1;
        k       <= '0;
        pass    <= '0;
      end
      if (walking) begin
        press = mat[k];
        unique case (pass)
          2'd0:    now = !press && !MODS[k];
          2'd1:    now = !press &&  MODS[k];
          2'd2:    now =  press &&  MODS[k];
          default: now =  press && !MODS[k];
        endcase
        if (mat[k] != held[k] && now && q_n == 0) begin
          held[k] <= press;
          if (k == 6'(K_CAPS)) begin
            real_shift <= press;
            if (!(menu_active && press) && ov_k == NOKEY && sent_shift != press) begin
              e[ne] = {!press, K_SHIFT}; ne = ne + 1'b1;
              sent_shift <= press;
            end
          end else if (k == 6'(K_SYM)) begin
            l_sym <= press;
          end else if (k == 6'(K_EXT)) begin
            l_ext <= press;
          end else if (press) begin
            if (l_ext && l_sym && k == 6'(K_D)) begin
              menu_kbd <= 1'b1;
            end else if (menu_active) begin
              menu_kev <= 1'b1;
              menu_key <= k;
            end else if (l_ext && k == 6'(K_CAPSLOCK)) begin
              kp_mode <= !kp_mode;
            end else if (l_ext && l_sym && dig != 0) begin
              if (dig <= 4) joy_mode0 <= 2'(dig - 1);
              else          joy_mode1 <= 2'(dig - 5);
            end else if (m[6:0] != NONE) begin
              desired = m[8] ? m[7] : real_shift;
              if (desired != sent_shift) begin
                e[ne] = {!desired, K_SHIFT}; ne = ne + 1'b1;
                sent_shift <= desired;
              end
              ov_k <= (desired != real_shift) ? k : NOKEY;
              e[ne] = {1'b0, m[6:0]}; ne = ne + 1'b1;
              rec[k] <= {1'b1, m[6:0]};
              if (repeats(m[6:0])) begin
                rep_on <= 1'b1; rep_first <= 1'b1; rep_due <= 1'b0; rep_ms <= '0; rep_k <= k; rep_code <= m[6:0];
              end else begin
                rep_on <= 1'b0; rep_due <= 1'b0;
              end
            end
          end else begin
            if (rec_k[7]) begin
              e[ne] = {1'b1, rec_k[6:0]}; ne = ne + 1'b1;
              rec[k] <= '0;
            end
            if (rep_k == k) begin
              rep_on <= 1'b0; rep_due <= 1'b0;
            end
            if (ov_k == k) begin
              ov_k <= NOKEY;
              if (sent_shift != real_shift) begin
                e[ne] = {!real_shift, K_SHIFT}; ne = ne + 1'b1;
                sent_shift <= real_shift;
              end
            end
          end
        end
        // next key (stay on this one while its change waits for the queue)
        if (!(mat[k] != held[k] && now && q_n != 0)) begin
          k <= (k == 6'd55) ? 6'd0 : k + 1'b1;
          if (k == 6'd55) begin
            pass <= pass + 1'b1;
            if (pass == 2'd3) walking <= 1'b0;
          end
        end
      end else if (rep_due && q_n == 0) begin
        e[0] = {1'b0, rep_code}; ne = 2'd1;
        rep_due   <= 1'b0;
        rep_first <= 1'b0;
        rep_ms    <= '0;
      end

      if (ne != 0) begin
        q0  <= e[0];
        q1  <= e[1];
        q_n <= ne;
      end
    end
  end
endmodule
