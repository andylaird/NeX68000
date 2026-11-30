"""dma1ch.vhd with one adder per address/count register instead of one per step size.

The upstream channel gives MAR seven adders (+1 +2 +4 -1 -2 -3 -4), DAR ten (+-1 +-2 +-4 -3 -6 +-8) and MTC two,
each a full-width add followed by a priority mux. Here each register's step is selected first (same priority order)
and added once: two's-complement wrap-around makes MAR + x"FFFFFFFD" equal to MAR - 3, so the results are identical.

Usage: python -I patch_dma1ch.py <upstream dma1ch.vhd> <output .vhd>
"""
import sys
from pathlib import Path

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
text = src.read_text(encoding="latin-1")      # byte for byte (Shift-JIS comments)


def replace_once(old, new):
    global text
    if text.count(old) != 1:
        raise SystemExit(f"expected exactly one match for:\n{old}")
    text = text.replace(old, new)


def chain(reg, steps):
    """The upstream if/elsif chain of '<reg><=<reg>+/-x"..."' lines, as written in dma1ch.vhd."""
    lines = []
    for i, (flag, op, k) in enumerate(steps):
        kw = "if" if i == 0 else "elsif"
        lines.append(f"\t\t\t\t{kw}({flag}='1')then\n\t\t\t\t\t{reg}<={reg}{op}x\"{k:08X}\";")
    return "\n".join(lines)


def step_mux(reg, steps, width):
    """Concurrent step select, in the same priority order, plus its enable."""
    mask = (1 << width) - 1
    digits = width // 4
    arms = [f'x"{(k if op == "+" else -k) & mask:0{digits}X}" when {flag}=\'1\' else' for flag, op, k in steps]
    return (f"\t{reg}_step <= " + "\n\t\t".join(arms) + " (others=>'0');\n"
            f"\t{reg}_step_en <= " + " or ".join(flag for flag, _, _ in steps) + ";\n")


MAR = [("MAR_incb", "+", 1), ("MAR_incw", "+", 2), ("MAR_incl", "+", 4), ("MAR_decb", "-", 1),
       ("MAR_decw", "-", 2), ("MAR_dec3", "-", 3), ("MAR_decl", "-", 4)]
DAR = [("DAR_inc8", "+", 8), ("DAR_dec8", "-", 8), ("DAR_incl", "+", 4), ("DAR_decl", "-", 4),
       ("DAR_dec6", "-", 6), ("DAR_dec3", "-", 3), ("DAR_incw", "+", 2), ("DAR_decw", "-", 2),
       ("DAR_incb", "+", 1), ("DAR_decb", "-", 1)]

# MAR and DAR: the whole arithmetic chain becomes one add. MAR's chain continues with loads (elsif), DAR's ends.
replace_once(chain("MAR", MAR) + "\n\t\t\t\telsif(MAR_loadh='1')then",
             "\t\t\t\tif(MAR_step_en='1')then\n\t\t\t\t\tMAR<=MAR+MAR_step;\n\t\t\t\telsif(MAR_loadh='1')then")
replace_once(chain("DAR", DAR) + "\n\t\t\t\tend if;",
             "\t\t\t\tif(DAR_step_en='1')then\n\t\t\t\t\tDAR<=DAR+DAR_step;\n\t\t\t\tend if;")
# MTC: -1 / -2 become one subtract.
replace_once("\t\t\t\tif(MTC_dec='1')then\n\t\t\t\t\tMTC<=MTC-x\"0001\";\n\t\t\t\telsif(MTC_dec2='1')then\n"
             "\t\t\t\t\tMTC<=MTC-x\"0002\";",
             "\t\t\t\tif(MTC_dec='1' or MTC_dec2='1')then\n\t\t\t\t\tMTC<=MTC-MTC_step;")

decls = ("signal\tMAR_step, DAR_step\t:std_logic_vector(31 downto 0);\n"
         "signal\tMAR_step_en, DAR_step_en\t:std_logic;\n"
         "signal\tMTC_step\t:std_logic_vector(15 downto 0);\n")
replace_once("signal\tMTC,BTC\t\t:std_logic_vector(15 downto 0);\n",
             "signal\tMTC,BTC\t\t:std_logic_vector(15 downto 0);\n" + decls)

# Concurrent step selects, right after the architecture's begin.
arch_begin = text.index("\nbegin\n", text.index("architecture"))
muxes = ("\n\t-- One adder per register (experiment, see patch_dma1ch.py).\n"
         + step_mux("MAR", MAR, 32) + step_mux("DAR", DAR, 32)
         + "\tMTC_step <= x\"0001\" when MTC_dec='1' else x\"0002\";\n")
text = text[:arch_begin + len("\nbegin\n")] + muxes + text[arch_begin + len("\nbegin\n"):]

dst.write_text(text, encoding="latin-1")
print(f"wrote {dst}")
