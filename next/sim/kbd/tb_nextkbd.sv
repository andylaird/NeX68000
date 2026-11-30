// Testbench: x68k_nextkbd against a model of the Next's key matrix and of KBCONV's xkb handshake.
// Checks the codes sent for each layer, SHIFT forced on / off around symbol keys and put back, break codes as recorded
// at make (Sym released first), EXTEND actions (keypad mode, joystick modes), and auto-repeat timing.
// Run: run_kbd.ps1
`timescale 1ns/1ps
module tb_nextkbd;
  logic clk = 1'b0;
  always #12.5 clk = !clk;                    // 40 MHz
  logic rst = 1'b1;

  // ---- the matrix: one 56-bit vector of keys held, read back through the scanned row
  logic [55:0] down = '0;
  wire  [7:0]  row_n;
  logic [6:0]  col_n;
  always_comb begin
    col_n = '1;
    for (int r = 0; r < 8; r++) if (!row_n[r]) begin
      for (int c = 0; c < 5; c++) if (down[r * 5 + c]) col_n[c] = 1'b0;
      if (down[40 + r * 2])     col_n[5] = 1'b0;
      if (down[40 + r * 2 + 1]) col_n[6] = 1'b0;
    end
  end

  // ---- KBCONV's side of the handshake: acknowledge a few clocks after the request, record the code
  logic       req, ack = 1'b0;
  logic [7:0] code;
  logic [3:0] rep = 4'd0, ival = 4'd0;        // delay 200 ms, interval 30 ms
  wire  [1:0] jm0, jm1;
  wire        kp;
  logic [7:0] got [$];
  time        got_t [$];
  always @(posedge clk) begin
    if (req && !ack) begin
      repeat (3) @(posedge clk);
      got.push_back(code);
      got_t.push_back($time);
      ack <= 1'b1;
    end else if (!req && ack) begin
      repeat (2) @(posedge clk);
      ack <= 1'b0;
    end
  end

  logic       menu_on = 1'b0;
  wire        m_kbd, m_kev;
  wire  [5:0] m_key;
  // a 1 kHz "ms" of 40 clocks keeps the repeat test short
  x68k_nextkbd #(.CLK_KHZ(40), .ROW_CLOCKS(8), .SAMPLE_SCANS(2)) dut (
    .clk, .rst, .key_row_n(row_n), .key_col_n(col_n), .xkb_req(req), .xkb_code(code), .xkb_ack(ack),
    .xkb_rep(rep), .xkb_int(ival), .joy_mode0(jm0), .joy_mode1(jm1), .kp_mode(kp), .dbg_last(),
    .menu_active(menu_on), .menu_kbd(m_kbd), .menu_kev(m_kev), .menu_key(m_key));
  int         n_kbd = 0;
  logic [5:0] mkeys [$];
  always @(posedge clk) begin
    if (m_kbd) n_kbd++;
    if (m_kev) mkeys.push_back(m_key);
  end

  localparam int CAPS = 0, Z = 1, X = 2, A = 5, Q = 10, K1 = 15, K2 = 16, K6 = 24, L = 31, SYM = 36, EXT = 40,
                 CAPSLOCK = 42, GRAPH = 43, BREAK = 46, QUOTE = 49, DELETE = 52, UP = 41;
  int errors = 0, checks = 0;

  task automatic settle(); repeat (600) @(posedge clk); endtask
  task automatic press(input int k);   down[k] = 1'b1; settle(); endtask
  task automatic release_(input int k); down[k] = 1'b0; settle(); endtask

  task automatic expect_codes(input string what, input logic [7:0] exp [$]);
    checks++;
    if (got != exp) begin
      string s = "", e = "";
      foreach (got[i]) s = {s, $sformatf(" %02h", got[i])};
      foreach (exp[i]) e = {e, $sformatf(" %02h", exp[i])};
      $display("FAIL %s: sent%s, expected%s", what, s, e);
      errors++;
    end else $display("ok   %s", what);
    got.delete();
    got_t.delete();
  endtask

  initial begin
    repeat (20) @(posedge clk);
    rst = 1'b0;
    settle();

    press(A); release_(A);
    expect_codes("A", '{8'h1E, 8'h9E});

    press(CAPS); press(A); release_(A); release_(CAPS);
    expect_codes("CAPS SHIFT + A", '{8'h70, 8'h1E, 8'h9E, 8'hF0});

    press(SYM); press(Z); release_(Z); release_(SYM);
    expect_codes("Sym+Z  ':'", '{8'h28, 8'hA8});

    press(SYM); press(L); release_(L); release_(SYM);
    expect_codes("Sym+L  '=' (SHIFT on, then back)", '{8'h70, 8'h0C, 8'h8C, 8'hF0});

    press(CAPS); press(SYM); press(Z); release_(Z); release_(SYM); release_(CAPS);
    expect_codes("CAPS + Sym+Z  ':' (SHIFT off, then back)", '{8'h70, 8'hF0, 8'h28, 8'hA8, 8'h70, 8'hF0});

    press(QUOTE); release_(QUOTE);
    expect_codes("the \" key (SHIFT 2)", '{8'h70, 8'h03, 8'h83, 8'hF0});

    press(SYM); press(X); release_(SYM); release_(X);
    expect_codes("Sym+X, Sym released first: the break is the make's code", '{8'h0E, 8'h8E});

    press(EXT); press(K1); release_(K1); press(UP); release_(UP); press(DELETE); release_(DELETE); release_(EXT);
    expect_codes("EXTEND + 1, UP, DELETE: F1, ROLL UP, DEL", '{8'h63, 8'hE3, 8'h38, 8'hB8, 8'h37, 8'hB7});

    press(GRAPH); press(A); release_(A); release_(GRAPH); press(BREAK); release_(BREAK);
    expect_codes("GRAPH + A, BREAK: CTRL A, ESC", '{8'h71, 8'h1E, 8'h9E, 8'hF1, 8'h01, 8'h81});

    press(EXT); press(CAPSLOCK); release_(CAPSLOCK); release_(EXT);
    checks++;
    if (!kp) begin $display("FAIL keypad mode not on"); errors++; end
    press(K1); release_(K1); press(SYM); press(L); release_(L); release_(SYM);
    press(EXT); press(CAPSLOCK); release_(CAPSLOCK); release_(EXT);
    press(K1); release_(K1);
    expect_codes("keypad mode: 1, Sym+L, then off: 1", '{8'h4B, 8'hCB, 8'h4A, 8'hCA, 8'h02, 8'h82});

    press(EXT); press(SYM); press(K2); release_(K2); press(K6); release_(K6); release_(SYM); release_(EXT);
    checks++;
    if (jm0 != 2'd1 || jm1 != 2'd1) begin $display("FAIL joystick modes %0d %0d, expected 1 1", jm0, jm1); errors++; end
    else $display("ok   EXTEND + Sym + 2 / 6: joystick modes 1 1");
    expect_codes("joystick mode keys send nothing", '{});

    // repeat: 200 ms delay, 30 ms interval (1 ms = 40 clocks = 1 us here)
    press(A);
    repeat (40 * 300) @(posedge clk);
    release_(A);
    checks++;
    begin
      int makes = 0;
      foreach (got[i]) if (got[i] == 8'h1E) makes++;
      // made at 0, repeats at about 200, 230, 260, 290
      if (makes != 5 || got[$] != 8'h9E) begin
        $display("FAIL repeat: %0d makes in 300 ms, expected 5", makes); errors++;
      end else $display("ok   repeat: 4 repeats in 300 ms (delay 200, interval 30)");
      got.delete(); got_t.delete();
    end

    press(SYM); press(Q); release_(Q); release_(SYM);
    expect_codes("Sym+Q (<=) sends nothing", '{});

    // the disk menu: EXTEND + SYM + D asks for it; while it is open, presses go to the menu, releases to the X68000
    press(EXT); press(SYM); press(7); release_(7); release_(SYM); release_(EXT);
    checks++;
    if (n_kbd != 1) begin $display("FAIL EXTEND + SYM + D: %0d menu requests, expected 1", n_kbd); errors++; end
    else $display("ok   EXTEND + SYM + D asks for the menu");
    expect_codes("... and sends nothing to the X68000", '{});
    press(A);                                        // held as the menu opens
    menu_on = 1'b1;
    press(UP); release_(UP); press(DELETE); release_(DELETE);
    release_(A);                                     // released in the menu: its break still goes out
    press(CAPS); release_(CAPS);
    menu_on = 1'b0;
    checks++;
    if (mkeys.size() != 2 || mkeys[0] != 6'(UP) || mkeys[1] != 6'(DELETE)) begin
      $display("FAIL menu keys: %0d events", mkeys.size()); errors++;
    end else $display("ok   menu open: UP, DELETE went to the menu");
    expect_codes("menu open: only A's make (before) and break (after) reach the X68000", '{8'h1E, 8'h9E});
    press(A); release_(A);
    expect_codes("menu closed: A again", '{8'h1E, 8'h9E});

    if (errors == 0) $display("PASSED: %0d checks", checks);
    else $display("FAILED: %0d of %0d checks", errors, checks);
    $finish;
  end
endmodule
