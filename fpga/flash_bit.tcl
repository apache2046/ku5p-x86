# flash_bit.tcl: the bitstream of a finished design (IN_DCP, default out_pc_soc/post_route.dcp) once more, for the configuration flash of the board (MT25QU256, 1.8 V, 4 data lines, wired for master SPI):
# only the options of the configuration differ, not the design. 4 lines at 51 MHz, read at the falling edge (the whole period counts: 6 ns of the flash + 3 ns of the FPGA of 17 ns at the fastest, 15 % above).
#   VM=vivado NOSNAP=1 TCL=flash_bit.tcl LOG=flash sh fpga/snap_build.sh <tag>
set in [expr {[info exists ::env(IN_DCP)] ? $::env(IN_DCP) : "out_pc_soc/post_route.dcp"}]
set out [file dirname $in]
open_checkpoint $in
foreach {k v} {BITSTREAM.GENERAL.COMPRESS TRUE BITSTREAM.CONFIG.SPI_BUSWIDTH 4 BITSTREAM.CONFIG.CONFIGRATE 51.0 BITSTREAM.CONFIG.SPI_FALL_EDGE YES CONFIG_VOLTAGE 1.8 CONFIG_MODE SPIx4} { set_property $k $v [current_design] }
puts ">>> SoC divider [get_property CLKOUT0_DIVIDE_F [get_cells u_soc_mmcm]], WNS [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]"
write_bitstream -force -bin_file "${out}/ku5p_x86_flash.bit"
puts ">>> [clock format [clock seconds]] FLASH BITSTREAM READY: ${out}/ku5p_x86_flash.bit"
