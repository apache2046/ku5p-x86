# slow_route.tcl - bitstream for tests on the board from a placement that misses its timing: the SoC clock is made slower before routing.
#   IN_DCP=out_pc_soc/pl_<directive>.dcp SOC_CLK_DIV_F=9.5 NOSNAP=1 TCL=slow_route.tcl LOG=slow fpga/snap_build.sh <tag>
#   SOC_CLK_RATE is fixed in the netlist, so the PC's clock runs slow by the same factor: never a release, and times measured by the PC must be corrected.
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
open_checkpoint $::env(IN_DCP)
source closing_lib.tcl
set old [get_property CLKOUT0_DIVIDE_F [get_cells u_soc_mmcm]]
puts ">>> [clock format [clock seconds]] $::env(IN_DCP): WNS=[wns_now] with the SoC clock 1500 MHz / $old"
set_property CLKOUT0_DIVIDE_F $::env(SOC_CLK_DIV_F) [get_cells u_soc_mmcm]
set c [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]
puts ">>> [clock format [clock seconds]] 1500 MHz / $::env(SOC_CLK_DIV_F): period [get_property PERIOD $c], WNS=[wns_now]; route_design..."
route_design
puts [format ">>> [clock format [clock seconds]] routed: WNS=%+.3f WHS=%+.3f" [wns_now] [whs_now]]
write_checkpoint -force "${outdir}/post_route_slow.dcp"
report_paths "${outdir}/route_slow_paths.rpt"
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force "${outdir}/ku5p_x86_pc_soc.bit"
puts ">>> [clock format [clock seconds]] BITSTREAM READY (SoC clock 1500 MHz / $::env(SOC_CLK_DIV_F) instead of / $old)"
