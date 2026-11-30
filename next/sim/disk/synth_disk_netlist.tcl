# Post-synthesis netlist of the disk controller (x68k_disk + FemtoRV32 + the firmware in its RAM) for tb_disk.sv,
# and its size on the XC7A35T.
#   vivado -mode batch -nojournal -source next/sim/disk/synth_disk_netlist.tcl
set here [file normalize [file dirname [info script]]]
set next [file normalize [file join $here .. ..]]
set out  [file join $next build sim_disk_netlist]
file mkdir $out
read_verilog [file join $next third_party learn-fpga FemtoRV RTL PROCESSOR femtorv32_quark.v]
read_verilog -sv [file join $next rtl x68k_disk.sv]
synth_design -top x68k_disk -part xc7a35tcsg324-2 -mode out_of_context \
  -generic FW_HEX=\"[file join $next build fw fw.hex]\" -generic FW_HEX_HI=\"[file join $next build fw fw_hi.hex]\"
create_clock -name clk -period 25.0 [get_ports clk]
report_utilization -file [file join $out utilization.rpt]
report_timing_summary -file [file join $out timing.rpt]
write_verilog -force -mode funcsim [file join $out x68k_disk_funcsim.v]
puts "NETLIST DONE"
