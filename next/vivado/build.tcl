# X68000 for the ZX Spectrum Next KS3 (Issue 5, XC7A35T-2CSG324): non-project Vivado build.
#   vivado -mode batch -nojournal -source next/vivado/build.tcl [-tclargs debug]
#     debug: with the HDMI debug screen (and the VGA strip): DEBUG_STRIP = 1.
# Makes the Next variant of the core's top level (next/tools/make_top.py), the core's source list and memory files
# (synth/tools/prepare.py, with the Next patches), then synthesises, places and routes x68k_next_top.
# Output: next/build/impl/ (reports, checkpoint) and next/build/card/machines/x68000/core3.bit.
set next [file normalize [file join [file dirname [info script]] ..]]
set proj [file normalize [file join $next ..]]
set part xc7a35tcsg324-2
set python [expr {$tcl_platform(platform) eq "windows" ? "python" : "python3"}]
set debug [expr {"debug" in $argv}]
set out  [file join $next build impl]
set card [file join $next build card machines x68000]
set sb   [file join $proj synth build]
file mkdir $out $card [file join $next build patched]

# ---- generated sources
# the disk controller's firmware, baked into its RAM
# (riscv64-unknown-elf-gcc: in WSL on Windows, natively elsewhere)
set fwsh [file join $next fw build.sh]
if {$tcl_platform(platform) eq "windows" && [regexp {^([A-Za-z]):(.*)$} $fwsh -> drv rest]} {
  exec -ignorestderr wsl sh "/mnt/[string tolower $drv]$rest" << ""   ;# empty stdin, or wsl waits on it
} else {
  exec -ignorestderr sh $fwsh
}
set fw_hex [file join $next build fw fw.hex]
set fw_hex_hi [file join $next build fw fw_hi.hex]
set up [file join $proj upstream rtl]
set pt [file join $next build patched]
exec $python -I [file join $next tools make_top.py]
exec $python -I [file join $next tools patch_dma1ch.py] [file join $up DMAC dma1ch.vhd] [file join $pt dma1ch.vhd]
exec $python -I [file join $next tools patch_diskemu_nod88.py] [file join $up diskemu diskemu.vhd] [file join $pt diskemu.vhd]
exec $python -I [file join $next tools patch_vcreg_rdmux.py] [file join $up VIDEO vcreg.vhd] [file join $pt vcreg.vhd]
exec $python -I [file join $next tools patch_fx68k_nanorom.py] [file join $up FX68K fx68k.sv] [file join $pt fx68k.sv]
exec $python -I [file join $next tools patch_kbconv.py] $up $pt
exec $python -I [file join $next tools patch_ram_style.py] $up $pt
exec $python -I [file join $next tools patch_diskemu_xdf_sram.py] [file join $up diskemu_xdf diskemu_misterFDC.vhd] [file join $pt diskemu_misterFDC.vhd]
exec $python -I [file join $proj synth tools prepare.py] \
  --top [file join $next build X68K_top.vhd] \
  --replace rtl/DMAC/dma1ch.vhd=[file join $pt dma1ch.vhd] \
  --replace rtl/diskemu/diskemu.vhd=[file join $pt diskemu.vhd] \
  --replace rtl/VIDEO/vcreg.vhd=[file join $pt vcreg.vhd] \
  --replace rtl/FX68K/fx68k.sv=[file join $pt fx68k.sv] \
  --replace rtl/MFP/MFP.vhd=[file join $pt MFP.vhd] \
  --replace rtl/MFP/KBIF/KBCONV.vhd=[file join $pt KBCONV.vhd] \
  --replace rtl/VIDEO/x68k_video_cdc.sv=[file join $pt x68k_video_cdc.sv] \
  --replace rtl/SPRITE/slinebuf.vhd=[file join $pt slinebuf.vhd] \
  --replace rtl/SPRITE/sprreg.vhd=[file join $pt sprreg.vhd] \
  --replace rtl/diskemu_xdf/diskemu_misterFDC.vhd=[file join $pt diskemu_misterFDC.vhd] \
  --replace rtl/MFP/KBIF/ktbln_m.vhd=[file join $pt ktbln_m.vhd] \
  --replace rtl/MFP/KBIF/ktble0_m.vhd=[file join $pt ktble0_m.vhd] \
  --replace rtl/sound/midiif/em3802.vhd=[file join $next rtl x68k_midi.sv] \
  --add [file join $next rtl x68k_sram_phy.sv] --add [file join $next rtl x68k_sram_mem.sv]
# the battery SRAM's defaults for a 2 MB machine with no ROM boot (MiSTer's say 7 MB and boot the IPL's ROM Human68k)
exec $python -I [file join $next tools patch_sramdefault.py] [file join $sb mem sramdefault.mem]

# ---- sources
read_vhdl -library altera_mf [file join $proj synth compat altera_mf_components.vhd]
read_verilog -sv [file join $proj synth compat altsyncram.sv]
source [file join $sb sources.tcl]
read_verilog -sv [list \
  [file join $next rtl from_nx32 sn_debounce.sv] \
  [file join $next rtl from_nx32 sn_pads.sv] \
  [file join $next rtl from_nx32 sn_dac.sv] \
  [file join $next rtl from_nx32 sn_tmds.sv] \
  [file join $next rtl from_nx32 sn_hdmi.sv] \
  [file join $next rtl x68k_hdmi.sv] \
  [file join $next rtl x68k_debug_screen.sv] \
  [file join $next rtl x68k_disk.sv] \
  [file join $next rtl x68k_scanconv.sv] \
  [file join $next rtl x68k_nextkbd.sv] \
  [file join $next rtl x68k_ps2probe.sv] \
  [file join $next rtl x68k_joy.sv] \
  [file join $next rtl x68k_osd.sv] \
  [file join $next rtl x68k_next_top.sv] ]
read_verilog [file join $next third_party learn-fpga FemtoRV RTL PROCESSOR femtorv32_quark.v]
read_xdc [file join $next vivado issue5_pins.xdc]
read_xdc [file join $next vivado x68k_timing.xdc]

cd $sb    ;# fx68k reads microrom.mem / nanorom.mem from the working directory

synth_design -top x68k_next_top -part $part -include_dirs [file join $sb inc] -generic DEBUG_STRIP=$debug -generic FW_HEX=\"$fw_hex\" -generic FW_HEX_HI=\"$fw_hex_hi\"
report_utilization -file [file join $out utilization_synth.rpt]
report_utilization -hierarchical -hierarchical_depth 3 -file [file join $out utilization_synth_hier.rpt]
write_checkpoint -force [file join $out post_synth.dcp]
# debug builds: the HDMI debug screen's clocks are asynchronous to everything it watches
if {$debug} {
  set dbg_clocks [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *u_mmcm_dbg/CLKOUT*}]]
  set_clock_groups -asynchronous -group $dbg_clocks
}

opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force [file join $out post_route.dcp]

report_utilization    -file [file join $out utilization.rpt]
report_utilization -hierarchical -hierarchical_depth 3 -file [file join $out utilization_hier.rpt]
report_timing_summary -file [file join $out timing.rpt] -max_paths 20
report_clock_interaction -file [file join $out clock_interaction.rpt]
report_methodology    -file [file join $out methodology.rpt]
report_io             -file [file join $out io.rpt]
# a global clock must only reach clock pins (and MMCMs / ODDRs): a clock used as logic data is a race on the board
# (upstream's "clk'event and clk='1' and ce='1'" made one; next/tools/make_top.py rewrites those)
set clock_as_data 0
foreach b [get_cells -hier -filter {REF_NAME =~ BUFG*}] {
  foreach p [get_pins -quiet -leaf -of_objects [get_nets -of_objects [get_pins $b/O]] -filter {DIRECTION == IN && !IS_CLOCK}] {
    set ref [get_property REF_NAME [get_cells -of_objects $p]]
    if {![string match "*MMCM*" $ref] && ![string match "BUFG*" $ref] && ![string match "ODDR*" $ref]} {
      puts "CRITICAL WARNING: clock [get_nets -of_objects [get_pins $b/O]] used as data at $p ($ref)"
      incr clock_as_data
    }
  }
}
puts "clock-as-data check: $clock_as_data"
write_bitstream -force [file join $card core3.bit]
puts "BUILD DONE"
