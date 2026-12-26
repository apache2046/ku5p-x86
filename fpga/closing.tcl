# closing.tcl - go on with a routed design whose timing is almost met: NOSNAP=1 TCL=closing.tcl fpga/snap_build.sh <tag>
#   rounds of phys_opt_design + route_design -tns_cleanup until WNS >= 0 or two rounds bring nothing; then reports and the bitstream (only if the timing is met)
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
open_checkpoint "${outdir}/post_route.dcp"
source closing_lib.tcl
# Designs with soc/konst.sv: SOC_CLK_DIV_F=9.125 takes the clock back to 164.38 MHz first (route_trial.tcl has made it slower); at the end the clock follows the result again
set konst [llength [get_cells -quiet -hier -filter {NAME =~ *u_k_rate}]]
if {$konst} { source soc_clock.tcl; if {[info exists ::env(SOC_CLK_DIV_F)]} { set_soc_clock $::env(SOC_CLK_DIV_F) } }
set r [close_timing 8]
if {$konst} { best_soc_clock; write_checkpoint -force "${outdir}/post_route.dcp"; source finish.tcl; exit }
report_paths "${outdir}/route_paths.rpt"
report_design_analysis -congestion -file "${outdir}/congestion.rpt"
report_utilization -file "${outdir}/route_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/route_hier.rpt"
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 20 -file "${outdir}/route_timing.rpt"
puts [format ">>> [clock format [clock seconds]] FINAL POST-ROUTE TIMING: WNS=%+.3f ns  WHS=%+.3f ns" [lindex $r 0] [lindex $r 1]]
write_checkpoint -force "${outdir}/post_route.dcp"
if {[lindex $r 0] >= 0.0 && [lindex $r 1] >= 0.0} {
  set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
  write_bitstream -force "${outdir}/ku5p_x86_pc_soc.bit"
  puts ">>> [clock format [clock seconds]] BITSTREAM READY: ${outdir}/ku5p_x86_pc_soc.bit"
}
