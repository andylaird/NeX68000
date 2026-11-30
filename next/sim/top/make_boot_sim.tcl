# Set up the boot simulation (tb_next_boot.sv) as a Vivado project, which works out the VHDL compile order, and
# write its xsim scripts. Needs the build's generated sources (next/vivado/build.tcl runs make_top.py, the patches and
# prepare.py first; their outputs are in next/build/ and synth/build/).
#   vivado -mode batch -nojournal -source next/sim/top/make_boot_sim.tcl
# then run_boot.ps1 compiles, elaborates and runs.
set here [file normalize [file dirname [info script]]]
set next [file normalize [file join $here .. ..]]
set proj [file normalize [file join $next ..]]
set sb   [file join $proj synth build]
set dir  [file join $next build sim_boot]

create_project -force boot_sim $dir -part xc7a35tcsg324-2
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]

# the core: the build's source list
set fh [open [file join $sb sources.tcl]]
foreach line [split [read $fh] "\n"] {
  if {[regexp {^read_(vhdl|verilog)( -sv)? \{(.*)\}$} $line -> kind sv f]} {
    add_files -norecurse $f
    if {$sv ne ""} { set_property FILE_TYPE SystemVerilog [get_files $f] }
  }
}
close $fh
add_files -norecurse [file join $proj synth compat altera_mf_components.vhd]
set_property LIBRARY altera_mf [get_files [file join $proj synth compat altera_mf_components.vhd]]
add_files -norecurse [file join $proj synth compat altsyncram.sv]
foreach f {from_nx32/sn_debounce.sv from_nx32/sn_pads.sv from_nx32/sn_dac.sv x68k_next_top.sv} {
  add_files -norecurse [file join $next rtl $f]
}
set_property include_dirs [list [file join $sb inc]] [get_filesets sources_1]
set_property top x68k_next_top [get_filesets sources_1]

add_files -fileset sim_1 -norecurse [list [file join $here tb_next_boot.sv] [file join $proj sramtest sim sram_model.sv]]
set_property include_dirs [list [file join $sb inc]] [get_filesets sim_1]
set_property top tb_next_boot [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

launch_simulation -scripts_only
puts "SIM SCRIPTS: [file join $dir boot_sim.sim sim_1 behav xsim]"
