# finish.tcl - reports and bitstream of the routed design in memory (route_trial.tcl, lastmile.tcl)
report_paths "${outdir}/route_paths.rpt"
report_design_analysis -congestion -file "${outdir}/congestion.rpt"
report_utilization -file "${outdir}/route_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/route_hier.rpt"
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 20 -file "${outdir}/route_timing.rpt"
report_bus_skew -file "${outdir}/bus_skew.rpt"
source ptr_bits.tcl; ptr_bits "${outdir}/ptr_bits.rpt"
check_timing -verbose -file "${outdir}/check_timing.rpt"
puts [format ">>> [clock format [clock seconds]] FINAL POST-ROUTE TIMING: WNS=%+.3f ns  WHS=%+.3f ns  WPWS=%+.3f ns" [wns_now] [whs_now] [wpws_now]]
if {[wpws_now] < 0.0} { puts ">>> PULSE WIDTH VIOLATED: not for a release"; puts [report_pulse_width -all_violators -return_string] }
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force "${outdir}/ku5p_x86_pc_soc.bit"
source soc_clock.tcl; design_sheet "${outdir}/design.txt" [list "${outdir}/ku5p_x86_pc_soc.bit" "${outdir}/route_timing.rpt" "${outdir}/route_util.rpt" "${outdir}/bus_skew.rpt" "${outdir}/ptr_bits.rpt" "${outdir}/check_timing.rpt"]
puts ">>> [clock format [clock seconds]] BITSTREAM READY: ${outdir}/ku5p_x86_pc_soc.bit"
