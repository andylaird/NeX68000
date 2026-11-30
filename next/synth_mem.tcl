# Out-of-context synthesis of the SRAM memory subsystem alone (XC7A35T), for its size and a first timing look.
#   vivado -mode batch -nojournal -source next/synth_mem.tcl
set here [file normalize [file dirname [info script]]]
set out  $here/build/synth_mem
file mkdir $out
read_verilog -sv [list $here/rtl/x68k_sram_phy.sv $here/rtl/x68k_sram_mem.sv]
synth_design -top x68k_sram_mem -part xc7a35tcsg324-2 -mode out_of_context
create_clock -name clk  -period 12.5 [get_ports clk]
create_clock -name vclk -period 25.0 [get_ports vclk]
set_clock_groups -asynchronous -group clk -group vclk
report_utilization -file $out/utilization.rpt
report_utilization -hierarchical -file $out/utilization_hier.rpt
report_timing_summary -file $out/timing.rpt
write_verilog -force -mode funcsim $out/x68k_sram_mem_netlist.v
puts "SYNTH DONE"
