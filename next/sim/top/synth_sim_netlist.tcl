# Post-synthesis netlist of the board top for the boot simulation: the same sources as next/vivado/build.tcl (run it,
# or at least its source-generation part, first), with the power-on reset shortened (POR_BITS = 8) and the hierarchy
# kept, so the testbench can watch fx68k's ports.
#   vivado -mode batch -nojournal -source next/sim/top/synth_sim_netlist.tcl
# Output: next/build/sim_boot_netlist/x68k_next_top_funcsim.v; then run_boot.ps1 -Netlist.
set here [file normalize [file dirname [info script]]]
set next [file normalize [file join $here .. ..]]
set proj [file normalize [file join $next ..]]
set sb   [file join $proj synth build]
set out  [file join $next build sim_boot_netlist]
file mkdir $out

read_vhdl -library altera_mf [file join $proj synth compat altera_mf_components.vhd]
read_verilog -sv [file join $proj synth compat altsyncram.sv]
source [file join $sb sources.tcl]
read_verilog -sv [list \
  [file join $next rtl from_nx32 sn_debounce.sv] \
  [file join $next rtl from_nx32 sn_pads.sv] \
  [file join $next rtl from_nx32 sn_dac.sv] \
  [file join $next rtl x68k_next_top.sv] ]

cd $sb    ;# fx68k reads microrom.mem / nanorom.mem from the working directory
synth_design -top x68k_next_top -part xc7a35tcsg324-2 -include_dirs [file join $sb inc] \
  -generic POR_BITS=8 -generic DISK_STUB=0 -flatten_hierarchy none
report_utilization -file [file join $out utilization.rpt]
write_verilog -force -mode funcsim [file join $out x68k_next_top_funcsim.v]
puts "NETLIST DONE"
