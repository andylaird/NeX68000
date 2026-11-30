"""Next build: a second keyboard input for the core's keyboard converter (rtl/MFP/KBIF/KBCONV.vhd), for the Next's
built-in keyboard (next/rtl/x68k_nextkbd.sv), and MFP.vhd passing it through.

KBCONV turns PS/2 scan codes into X68000 key codes through its tables. The new input skips the tables: it takes an
X68000 key code directly and goes through the same path after the table look-up (KS_RDTBL), so the MFP sees it
exactly as a key from the PS/2 keyboard (including the repeat handling: a second make of the same code is sent as
break + make, as KBCONV does for PS/2 typematic repeats).

  xkb_req, xkb_code, xkb_ack   four-phase handshake on KBCONV's clock: xkb_code = {break, code(6:0)} is held with
                               xkb_req high until xkb_ack rises; then xkb_req falls and xkb_ack follows.
                               Taken only in KS_IDLE between PS/2 sequences (not after an E0 or F0 prefix).
  xkb_rep, xkb_int             the repeat delay and interval the X68000 last set (KBREP, KBINT), for the Next
                               keyboard's own auto-repeat.

Without a PS/2 keyboard KBCONV waited forever for the keyboard's reset reply (KS_RESET_BAT) and never reached
KS_IDLE, so nothing else could get through. Now any wait on the PS/2 keyboard (reset, ID, LEDs, typematic) gives up
after about 1.5 s: KBCONV goes on without a PS/2 keyboard (xkb_nokb), skipping the LED and typematic commands, until
a PS/2 keyboard sends something.

Usage: python -I next/tools/patch_kbconv.py UPSTREAM_RTL OUT_DIR   (writes OUT_DIR/KBCONV.vhd, OUT_DIR/MFP.vhd)
"""
import sys
from pathlib import Path

PORTS = """\tkbrx\t:out std_logic;
\txkb_req\t:in std_logic\t:='0';
\txkb_code\t:in std_logic_vector(7 downto 0)\t:=(others=>'0');
\txkb_ack\t:out std_logic;
\txkb_rep\t:out std_logic_vector(3 downto 0);
\txkb_int\t:out std_logic_vector(3 downto 0);
"""


def sub(text, old, new, count, what):
    n = text.count(old)
    if n != count:
        raise SystemExit(f"patch_kbconv: {what}: expected {count}, found {n}")
    return text.replace(old, new)


def main():
    up, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)

    # ---- KBCONV
    t = (up / "MFP" / "KBIF" / "KBCONV.vhd").read_text(encoding="latin-1")
    t = sub(t, "\tkbrx\t:out std_logic;\n", PORTS, 1, "KBCONV port kbrx")
    t = sub(t, "signal\tKB_PERR\t\t:std_logic;\n",
            "signal\tKB_PERR\t\t:std_logic;\n"
            "-- Next: the built-in keyboard's input (x68k_nextkbd), and going on without a PS/2 keyboard\n"
            "signal\txkb_sel\t\t:std_logic;\n"
            "signal\txkb_codel\t:std_logic_vector(6 downto 0);\n"
            "signal\txkb_ackr\t:std_logic;\n"
            "signal\txkb_nokb\t:std_logic;\n"
            "constant XKB_WDMAX\t:integer\t:=1500*SFTCYC;\t-- about 1.5 s of SFT ticks\n"
            "signal\txkb_wd\t\t:integer range 0 to XKB_WDMAX;\n", 1, "KB_PERR signal")
    t = sub(t, "\t\t\t\tKBEN<='0';\n",
            "\t\t\t\tKBEN<='0';\n\t\t\t\txkb_sel<='0';\n\t\t\t\txkb_codel<=(others=>'0');\n\t\t\t\txkb_ackr<='0';\n\t\t\t\txkb_nokb<='0';\n"
            "\t\t\t\txkb_wd<=0;\n", 1, "reset values")
    t = sub(t, "\t\t\t\tEND_SET<='0';\n\t\t\t\tif(WAITCNT>0)then\n",
            "\t\t\t\tEND_SET<='0';\n"
            "\t\t\t\tif(KBSTATE=KS_IDLE or KBSTATE=KS_RDTBL or KBSTATE=KS_REP or KBSTATE=KS_WINT or "
            "KBSTATE=KS_SENDDONE)then\n"
            "\t\t\t\t\txkb_wd<=0;\n"
            "\t\t\t\telsif(SFT='1' and xkb_wd/=XKB_WDMAX)then\n"
            "\t\t\t\t\txkb_wd<=xkb_wd+1;\n"
            "\t\t\t\tend if;\n"
            "\t\t\t\tif(KB_RXEDx='1')then\n"
            "\t\t\t\t\txkb_nokb<='0';\n"
            "\t\t\t\tend if;\n"
            "\t\t\t\tif(xkb_req='0')then\n"
            "\t\t\t\t\txkb_ackr<='0';\n"
            "\t\t\t\tend if;\n"
            "\t\t\t\tif(WAITCNT>0)then\n", 1, "main process start")
    t = sub(t, "\t\t\t\t\twhen KS_LEDS =>\n\t\t\t\t\t\tif(KB_BUSY='0')then\n",
            "\t\t\t\t\twhen KS_LEDS =>\n\t\t\t\t\t\tif(xkb_nokb='1')then\n\t\t\t\t\t\t\tKBSTATE<=KS_IDLE;\n"
            "\t\t\t\t\t\telsif(KB_BUSY='0')then\n", 1, "KS_LEDS")
    t = sub(t, "\t\t\t\t\twhen KS_SETREP =>\n\t\t\t\t\t\tif(KB_BUSY='0')then\n",
            "\t\t\t\t\twhen KS_SETREP =>\n\t\t\t\t\t\tif(xkb_nokb='1')then\n\t\t\t\t\t\t\tKBSTATE<=KS_SENDDONE;\n"
            "\t\t\t\t\t\telsif(KB_BUSY='0')then\n", 1, "KS_SETREP")
    t = sub(t, "\t\t\t\t\twhen KS_IDLE =>\n", "\t\t\t\t\twhen KS_IDLE =>\n\t\t\t\t\t\txkb_sel<='0';\n", 1, "KS_IDLE")
    t = sub(t, "\t\t\t\t\t\t\t\tKBSTATE<=KS_LEDS;\n\t\t\t\t\t\t\tend if;\n\t\t\t\t\t\tend if;\n\t\t\t\t\twhen KS_RDTBL =>\n",
            "\t\t\t\t\t\t\t\tKBSTATE<=KS_LEDS;\n\t\t\t\t\t\t\tend if;\n"
            "\t\t\t\t\t\telsif(xkb_req='1' and xkb_ackr='0' and E0en='0' and E1en='0' and F0en='0')then\n"
            "\t\t\t\t\t\t\txkb_ackr<='1';\n"
            "\t\t\t\t\t\t\txkb_sel<='1';\n"
            "\t\t\t\t\t\t\tF0en<=xkb_code(7);\n"
            "\t\t\t\t\t\t\txkb_codel<=xkb_code(6 downto 0);\n"
            "\t\t\t\t\t\t\tKBSTATE<=KS_RDTBL;\n"
            "\t\t\t\t\t\t\tWAITCNT<=2;\n"
            "\t\t\t\t\t\tend if;\n\t\t\t\t\twhen KS_RDTBL =>\n", 1, "KS_IDLE end")
    t = sub(t, "\t\t\t\t\twhen others =>\n\t\t\t\t\t\tKBSTATE<=KS_IDLE;\n\t\t\t\t\tend case;\n\t\t\t\tend if;\n",
            "\t\t\t\t\twhen others =>\n\t\t\t\t\t\tKBSTATE<=KS_IDLE;\n\t\t\t\t\tend case;\n\t\t\t\tend if;\n"
            "\t\t\t\tif(xkb_wd=XKB_WDMAX)then\n"
            "\t\t\t\t\txkb_wd<=0;\n"
            "\t\t\t\t\txkb_nokb<='1';\n"
            "\t\t\t\t\tWAITCNT<=0;\n"
            "\t\t\t\t\tWAITSFT<=0;\n"
            "\t\t\t\t\tKBEN<='1';\n"
            "\t\t\t\t\tKBSTATE<=KS_IDLE;\n"
            "\t\t\t\tend if;\n", 1, "main process end")
    t = sub(t, "\tkbout<=KB_RXDAT;\n",
            "\tkbout<=KB_RXDAT;\n\txkb_ack<=xkb_ackr;\n\txkb_rep<=KBREP;\n\txkb_int<=KBINT;\n", 1, "kbout")
    t = sub(t, "\teffective_tbldat <=\tcombo_code when",
            "\teffective_tbldat <=\txkb_codel when xkb_sel='1' else\n\t\t\t\t\t\tcombo_code when", 1,
            "effective_tbldat")
    (out / "KBCONV.vhd").write_text(t, encoding="latin-1")

    # ---- MFP: the entity and the KBCONV component get the ports; the instance passes them on
    t = (up / "MFP" / "MFP.vhd").read_text(encoding="latin-1")
    t = sub(t, "\tkbrx\t:out std_logic;\n", PORTS, 2, "MFP port kbrx")
    t = sub(t, "\t\tkbrx\t=>kbrx,\n",
            "\t\tkbrx\t=>kbrx,\n\t\txkb_req\t=>xkb_req,\n\t\txkb_code\t=>xkb_code,\n\t\txkb_ack\t=>xkb_ack,\n"
            "\t\txkb_rep\t=>xkb_rep,\n\t\txkb_int\t=>xkb_int,\n", 1, "MFP KBCONV instance")
    (out / "MFP.vhd").write_text(t, encoding="latin-1")
    print(f"wrote {out / 'KBCONV.vhd'}, {out / 'MFP.vhd'}")


if __name__ == "__main__":
    main()
