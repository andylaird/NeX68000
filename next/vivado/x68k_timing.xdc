# X68000 for the Next: clock relationships and timing exceptions (pins are in issue5_pins.xdc).

# ---- clock domains
# System side: 80 MHz (memory, video rendering) and 40 MHz (CPU and peripherals), from u_mmcm_sys, edges aligned.
# Scan side: the dot clock the mode needs (38.86, 69.55 or 50.35 MHz), through the mux, and u_mmcm_scan's outputs
# from it. The core crosses between the two through its own synchronisers (x68k_video_snapshot) and the dual-clock
# scanline buffers, as on MiSTer, where the video PLL is asynchronous to the system PLL too.
set sys_clocks [get_clocks -of_objects [get_pins {u_mmcm_sys/CLKOUT1 u_mmcm_sys/CLKOUT2}]]
set dot38 [get_clocks -include_generated_clocks -of_objects [get_pins u_mmcm_sys/CLKOUT0]]
set dot69 [get_clocks -include_generated_clocks -of_objects [get_pins u_mmcm_vid/CLKOUT0]]
set dot50 [get_clocks -include_generated_clocks -of_objects [get_pins u_mmcm_vid/CLKOUT1]]
set_clock_groups -asynchronous -group $sys_clocks   -group [get_clocks -include_generated_clocks -of_objects [get_pins {u_mmcm_sys/CLKOUT0 u_mmcm_vid/CLKOUT0 u_mmcm_vid/CLKOUT1}]]
# only one dot clock runs through the mux at a time
set_clock_groups -physically_exclusive -group $dot38 -group $dot69 -group $dot50

# ---- CPU bus into the memory system
# The bus (X68mmapCV's ram_*) is launched by the 40 MHz clock and captured only on the 80 MHz edges that coincide with
# a 40 MHz edge (x68k_sram_mem, bq_*): two memory clocks.
# (also the auxiliary port's inputs, aq_*, from the disk controller on the same 40 MHz clock)
set mem_in [get_cells -hierarchical -filter {NAME =~ *u_core/MEM/bq_* || NAME =~ *u_core/MEM/aq_*}]
set_multicycle_path -setup 2 -end -from [get_clocks -of_objects [get_pins u_mmcm_sys/CLKOUT2]] -to $mem_in
set_multicycle_path -hold  1 -end -from [get_clocks -of_objects [get_pins u_mmcm_sys/CLKOUT2]] -to $mem_in

# ---- asynchronous inputs: synchronised in logic
set_false_path -from [get_ports {btn_reset_n_i btn_divmmc_n_i btn_multiface_n_i}]
set_false_path -from [get_ports {ps2_clk_io ps2_data_io ps2_pin6_io ps2_pin2_io}]
set_false_path -from [get_ports {joyp1_i joyp2_i joyp3_i joyp4_i joyp6_i joyp9_i}]
# the video-clock controller's view of the scan MMCM's lock and of the core's requested mode (both synchronised)
set_false_path -to [get_cells {lock_s1_reg req_s1_reg[*]}]
set_false_path -from [get_ports esp_rx_i]
# the SD card's data input: sampled by the disk controller's SPI (at 20 MHz or less, half a period after the edge)
set_false_path -from [get_ports sd_miso_i]
