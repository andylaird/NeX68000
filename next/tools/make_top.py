"""Make the Next variant of the core's top level: upstream rtl/X68K_top.vhd with its memory system replaced.

Removes memcont (SDRAM controller and caches), tvram_ddr (TVRAM in DDR3) and gvram_ctrl (half of GVRAM in block RAM),
their glue, and the SDRAM and DDR3 ports; adds x68k_sram_mem (next/rtl) and the KS3 SRAM pins. The D88 floppy path's
whole-image buffer was in memcont too (fde_*, fec_*): those inputs are tied off (the Next build uses the XDF path,
disk_mode = '1').

Usage: python -I next/tools/make_top.py [--upstream DIR] [--out FILE]   (default: next/build/X68K_top.vhd)
"""
import argparse
import re
from pathlib import Path

NEXT = Path(__file__).resolve().parent.parent

SRAM_PORTS = """\tram_addr_o	:out std_logic_vector(20 downto 0);	-- KS3 SRAM (IS61WV204816BLL-10)
\tram_data_io	:inout std_logic_vector(15 downto 0);
\tram_cs_n_o	:out std_logic;
\tram_oe_n_o	:out std_logic;
\tram_we_n_o	:out std_logic;
\tram_ub_n_o	:out std_logic;
\tram_lb_n_o	:out std_logic;
\t-- debug probes for the board top's diagnostic strip (x68k_next_top, DEBUG_STRIP)
\taux_addr	:in std_logic_vector(20 downto 0);	-- the memory system's auxiliary port (the disk controller)
\taux_wdat	:in std_logic_vector(15 downto 0);
\taux_req	:in std_logic;
\taux_we	:in std_logic;
\taux_rdat	:out std_logic_vector(15 downto 0);
\taux_ack	:out std_logic;
\tdbg_flags	:out std_logic_vector(7 downto 0);	-- system clock
\tdbg_addr	:out std_logic_vector(23 downto 0);	-- the CPU's address (system clock)
\tdbg_as_n	:out std_logic;
\tdbg_rw_n	:out std_logic;
\tdbg_mem	:out std_logic_vector(15 downto 0);	-- x68k_sram_mem's state (its dbg output)
\tdbg_io	:out std_logic_vector(7 downto 0);	-- the I/O wait sources
\tdbg_gfx	:out std_logic_vector(15 downto 0);	-- graphics: VC enables / mode (sys), vidcont's GVRAM read requests (vid)
\tdbg_pix_nz	:out std_logic;	-- scan clock: the core's pixel is not black (before contrast)
\t-- the Next's built-in keyboard (x68k_nextkbd): X68000 key codes into the keyboard converter (next/tools/patch_kbconv.py)
\txkb_req	:in std_logic;
\txkb_code	:in std_logic_vector(7 downto 0);
\txkb_ack	:out std_logic;
\txkb_rep	:out std_logic_vector(3 downto 0);
\txkb_int	:out std_logic_vector(3 downto 0);
"""

COMPONENT = """
component x68k_sram_mem
port(
	clk, rst, vclk, sclk	:in std_logic;
	b_addr		:in std_logic_vector(22 downto 0);
	b_wdat		:in std_logic_vector(15 downto 0);
	b_rdat		:out std_logic_vector(15 downto 0);
	b_rd		:in std_logic;
	b_wr		:in std_logic_vector(1 downto 0);
	b_rmw		:in std_logic_vector(1 downto 0);
	b_rmwmsk	:in std_logic_vector(15 downto 0);
	b_ack		:out std_logic;
	g00_addr, g01_addr, g02_addr, g03_addr, g10_addr, g11_addr, g12_addr, g13_addr	:in std_logic_vector(23 downto 0);
	g00_rd, g01_rd, g02_rd, g03_rd, g10_rd, g11_rd, g12_rd, g13_rd	:in std_logic;
	g00_rdat, g01_rdat, g02_rdat, g03_rdat, g10_rdat, g11_rdat, g12_rdat, g13_rdat	:out std_logic_vector(15 downto 0);
	gmode		:in std_logic_vector(1 downto 0);
	memres		:in std_logic;
	t0_addr, t1_addr	:in std_logic_vector(21 downto 0);
	t0_rd, t1_rd	:in std_logic;
	t0_rdat0, t0_rdat1, t0_rdat2, t0_rdat3, t1_rdat0, t1_rdat1, t1_rdat2, t1_rdat3	:out std_logic_vector(15 downto 0);
	g0_caddr, g1_caddr, g2_caddr, g3_caddr	:in std_logic_vector(23 downto 8);
	g0_clear, g1_clear, g2_clear, g3_clear	:in std_logic;
	cpy_src, cpy_dst	:in std_logic_vector(16 downto 0);
	cpy_plane	:in std_logic_vector(3 downto 0);
	cpy_req		:in std_logic;
	cpy_ack		:out std_logic;
	aux_addr	:in std_logic_vector(20 downto 0);
	aux_wdat	:in std_logic_vector(15 downto 0);
	aux_req, aux_we	:in std_logic;
	aux_rdat	:out std_logic_vector(15 downto 0);
	aux_ack		:out std_logic;
	initdone	:out std_logic;
	dbg		:out std_logic_vector(15 downto 0);
	ram_addr_o	:out std_logic_vector(20 downto 0);
	ram_data_io	:inout std_logic_vector(15 downto 0);
	ram_cs_n_o, ram_oe_n_o, ram_we_n_o, ram_ub_n_o, ram_lb_n_o	:out std_logic
);
end component;
signal	mem_rst	:std_logic;
"""

INSTANCE = """	-- Memory: main RAM, GVRAM, TVRAM and ROM all in the KS3's SRAM (next/rtl/x68k_sram_mem.sv).
	mem_rst <= not mem_rstn;
	mc_g0_caddr <= gvclr_caddr when gvclr_active='1' else g0_caddr;
	mc_g0_clear <= '1' when gvclr_active='1' else g0_clear;

	MEM : x68k_sram_mem port map(
		clk => ramclk, rst => mem_rst, vclk => vidclk, sclk => sysclk,
		b_addr => ram_addr, b_wdat => ram_wdat, b_rdat => ram_rdat, b_rd => ram_rd, b_wr => ram_wr,
		b_rmw => ram_rmw, b_rmwmsk => ram_rmwmask, b_ack => ram_ack,
		g00_addr => g00_addr, g01_addr => g01_addr, g02_addr => g02_addr, g03_addr => g03_addr,
		g10_addr => g10_addr, g11_addr => g11_addr, g12_addr => g12_addr, g13_addr => g13_addr,
		g00_rd => g00_rd, g01_rd => g01_rd, g02_rd => g02_rd, g03_rd => g03_rd,
		g10_rd => g10_rd, g11_rd => g11_rd, g12_rd => g12_rd, g13_rd => g13_rd,
		g00_rdat => g00_rdat, g01_rdat => g01_rdat, g02_rdat => g02_rdat, g03_rdat => g03_rdat,
		g10_rdat => g10_rdat, g11_rdat => g11_rdat, g12_rdat => g12_rdat, g13_rdat => g13_rdat,
		gmode => vr_GR_CMODE, memres => vr_GR_SIZE,
		t0_addr => t0_addr, t1_addr => t1_addr, t0_rd => t0_rd, t1_rd => t1_rd,
		t0_rdat0 => t0_rdat0, t0_rdat1 => t0_rdat1, t0_rdat2 => t0_rdat2, t0_rdat3 => t0_rdat3,
		t1_rdat0 => t1_rdat0, t1_rdat1 => t1_rdat1, t1_rdat2 => t1_rdat2, t1_rdat3 => t1_rdat3,
		g0_caddr => mc_g0_caddr, g1_caddr => g1_caddr, g2_caddr => g2_caddr, g3_caddr => g3_caddr,
		g0_clear => mc_g0_clear, g1_clear => g1_clear, g2_clear => g2_clear, g3_clear => g3_clear,
		cpy_src => ram_cpys, cpy_dst => ram_cpyd, cpy_plane => ram_cplane, cpy_req => ram_cpy, cpy_ack => ram_cpya,
		aux_addr => aux_addr, aux_wdat => aux_wdat, aux_req => aux_req, aux_we => aux_we, aux_rdat => aux_rdat,
		aux_ack => aux_ack,
		initdone => ram_inidone, dbg => dbg_mem,
		ram_addr_o => ram_addr_o, ram_data_io => ram_data_io, ram_cs_n_o => ram_cs_n_o, ram_oe_n_o => ram_oe_n_o,
		ram_we_n_o => ram_we_n_o, ram_ub_n_o => ram_ub_n_o, ram_lb_n_o => ram_lb_n_o
	);

	-- debug probes
	dbg_flags <= cpu_rstn & srstn & pwr_rstn & dem_initdone & contval(3+context downto context);
	dbg_addr  <= mpu_addr;
	dbg_as_n  <= i_ASn;
	dbg_rw_n  <= i_rwn;
	dbg_gfx   <= vr_GRPEN(3 downto 0) & vr_GR_SIZE & vr_GR_CMODE & vr_TXTEN &
	             g13_rd & g12_rd & g11_rd & g10_rd & g03_rd & g02_rd & g01_rd & g00_rd;
	dbg_io    <= iowait_rcpy & iowait_opm & iowait_sasi & vr_rcpybusy & vr_rcpybgn &
	             conv_std_logic_vector(opm_wstate, 2) & iowait;
	dbg_pix_nz <= '1' when (vidRF /= "000000" or vidGF /= "000000" or vidBF /= "000000") else '0';

	-- the D88 floppy emulator's image buffer was in SDRAM (memcont); the Next build uses the XDF path
	dem_fderamrdat <= (others => '0');
	dem_fecramrdat <= (others => '0');
	dem_fecrambusy <= '0';

"""


def sub_once(pattern, repl, text, what, flags=re.S):
    new, n = re.subn(pattern, lambda m: repl, text, count=1, flags=flags)
    if n != 1:
        raise SystemExit(f"make_top: {what} not found")
    return new


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--upstream", type=Path, default=NEXT.parent / "upstream")
    ap.add_argument("--out", type=Path, default=NEXT / "build" / "X68K_top.vhd")
    args = ap.parse_args()
    text = (args.upstream / "rtl" / "X68K_top.vhd").read_text(encoding="latin-1")

    # ports: SDRAM and DDR3 out, SRAM in (where the SDRAM ports were)
    text = sub_once(r"[ \t]*pMemCke\s*:.*?pMemDat\s*:[^\n]*\n", SRAM_PORTS, text, "SDRAM ports")
    text = sub_once(r"[ \t]*DDRAM_CLK\s*:.*?DDRAM_BUSY\s*:[^\n]*\n", "", text, "DDR3 ports")
    # component and signal declarations, in the architecture's declarative part
    m = re.search(r"signal\s+ram_inidone\s*:\s*std_logic\s*;[^\n]*\n", text)
    if not m:
        raise SystemExit("make_top: ram_inidone signal not found")
    text = text[:m.end()] + COMPONENT + text[m.end():]
    # the memory instances and their glue: from the TVRAM/SDRAM split comment to the last GVRAM read-data mux
    text = sub_once(r"[ \t]*-- TVRAM \(E00000-E7FFFF byte address.*?g13_rdat\s*<=[^\n]*\n", INSTANCE, text,
                    "memory instances")
    # pVideoF1 is a 'buffer' port that is also read inside. xsim (VHDL-93) won't associate it with the CRTC's 'out'
    # formal, and VHDL-2008 is not an option ('context' is a signal name here), so the field goes through an internal
    # signal and the port becomes a plain 'out'. Same behaviour.
    text = sub_once(r"pVideoF1\s*:buffer\s+std_logic", "pVideoF1        :out std_logic", text, "pVideoF1 port",
                    flags=0)
    text = re.sub(r"\bpVideoF1\b(?!\s*:out)", "vid_f1", text)
    text = text.replace("signal\tmem_rst\t:std_logic;\n", "signal\tmem_rst\t:std_logic;\nsignal\tvid_f1\t:std_logic;\n", 1)
    text = text.replace("\tmem_rst <= not mem_rstn;\n", "\tmem_rst <= not mem_rstn;\n\tpVideoF1 <= vid_f1;\n", 1)
    # "elsif(clk' event and clk='1' and ce='1')then": Vivado keeps clk='1' as a data term in the enable logic (the
    # clock becomes a LUT input), so on the board the enable depends on a race against the clock's own edge. It hung
    # the CPU on the OPM's wait states (E90003). Rewritten as "elsif rising_edge(clk) then if(ce)then", closing the
    # extra 'if' before the process's last 'end if;'.
    pat = re.compile(r"elsif\s*\(\s*(\w+)\s*'\s*event\s+and\s+\1\s*=\s*'1'\s+and\s+(.+?)\)\s*then", re.I)
    n_fixed = 0
    while True:
        m = pat.search(text)
        if not m:
            break
        end_proc = re.compile(r"end\s+process\s*;", re.I).search(text, m.end())
        last_endif = None
        for e in re.finditer(r"end\s+if\s*;", text[m.end():end_proc.start()], re.I):
            last_endif = e
        if last_endif is None:
            raise SystemExit("make_top: no 'end if;' after a clock-enable process")
        cut = m.end() + last_endif.start()
        text = (text[:m.start()] + f"elsif rising_edge({m[1]}) then if({m[2]})then" + text[m.end():cut] +
                "end if; " + text[cut:])
        n_fixed += 1
    if n_fixed != 3:
        raise SystemExit(f"make_top: expected 3 clock-and-enable processes, found {n_fixed}")
    # the CPU waits for the memory system's power-on clear of main RAM (ram_inidone), not only the video side
    text = sub_once(r"cpu_rstn<=plllock and rstn and pwr_rstn and ldr_done and dem_initdone and \(not inj_busy\);",
                    "cpu_rstn<=plllock and rstn and pwr_rstn and ldr_done and dem_initdone and (not inj_busy) and ram_inidone;",
                    text, "cpu_rstn", flags=0)
    # vidcont's input 'hrl' (unused inside it) is missing from X68K_top's component and instance; synthesis leaves it
    # open with a warning, xsim refuses to elaborate. Give it a constant.
    comp = re.search(r"component vidcont.*?end component;", text, re.S)
    if not comp:
        raise SystemExit("make_top: vidcont component not found")
    body = comp[0].replace("\tvpstart\t:in std_logic;\n", "\tvpstart\t:in std_logic;\n\thrl\t:in std_logic;\n", 1)
    if body == comp[0]:
        raise SystemExit("make_top: vidcont component's vpstart port not found")
    text = text[:comp.start()] + body + text[comp.end():]
    text = sub_once(r"\t\tvpstart\t=>VPSTART,\n", "\t\tvpstart\t=>VPSTART,\n\t\thrl\t\t=>'0',\n", text, "vidcont vpstart",
                    flags=0)
    # FC0000-FDFFFF is the SCSI ROM slot, empty on this machine: a bus error, as on a real X68000 without SCSI. The IPL
    # probes it for ROM boot (its default ROM boot address, ED000C = FC0000) under a temporary bus-error handler; the
    # memory system's FFFF there made it jsr to FFFFFFFF ("an error has occurred, please reset").
    text = sub_once(r"fpu_absent_cs='1'\) else '1';",
                    "fpu_absent_cs='1' or\n\t                        abus(23 downto 17)=\"1111110\") else '1';",
                    text, "bus error decode", flags=0)
    # the Next keyboard's input to the MFP's keyboard converter (MFP.vhd and KBCONV.vhd from patch_kbconv.py)
    comp = re.search(r"component\s+MFP\b.*?end component;", text, re.S)
    if not comp:
        raise SystemExit("make_top: MFP component not found")
    body = comp[0].replace("\tkbrx\t:out std_logic;\n",
                           "\tkbrx\t:out std_logic;\n\txkb_req\t:in std_logic\t:='0';\n"
                           "\txkb_code\t:in std_logic_vector(7 downto 0)\t:=(others=>'0');\n\txkb_ack\t:out std_logic;\n"
                           "\txkb_rep\t:out std_logic_vector(3 downto 0);\n\txkb_int\t:out std_logic_vector(3 downto 0);\n", 1)
    if body == comp[0]:
        raise SystemExit("make_top: MFP component's kbrx port not found")
    text = text[:comp.start()] + body + text[comp.end():]
    text = sub_once(r"\t\tkbrx\t=>open,\n",
                    "\t\tkbrx\t=>open,\n\t\txkb_req\t=>xkb_req,\n\t\txkb_code\t=>xkb_code,\n\t\txkb_ack\t=>xkb_ack,\n"
                    "\t\txkb_rep\t=>xkb_rep,\n\t\txkb_int\t=>xkb_int,\n", text, "MFP instance kbrx", flags=0)
    for gone in (r"=>\s*pMem\w+", r"=>\s*DDRAM_\w+", r"\bRAM\s*:\s*memcont", r":\s*tvram_ddr\s+port\s+map", r":\s*gvram_ctrl\s+generic\s+map"):
        hit = re.search(rf"^[^-\n]*{gone}", text, re.M)
        if hit:
            raise SystemExit(f"make_top: still referenced: {hit[0].strip()}")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(text, encoding="latin-1")
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
