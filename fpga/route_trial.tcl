# route_trial.tcl - route the chosen placement: IN_DCP=out_pc_soc/pl_<directive>.dcp NOSNAP=1 TCL=route_trial.tcl fpga/snap_build.sh <tag>; then rounds of closing, reports, bitstream (always written; the log says whether the timing is met)
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
open_checkpoint $::env(IN_DCP)
source closing_lib.tcl
puts ">>> [clock format [clock seconds]] route_design (Explore) of $::env(IN_DCP), WNS=[wns_now]..."
route_design -directive Explore
write_checkpoint -force "${outdir}/post_route.dcp"
# Designs with soc/konst.sv (s33 on): a few rounds, then the clock follows the result (soc_clock.tcl); older ones have to meet the clock they were made for
set konst [llength [get_cells -quiet -hier -filter {NAME =~ *u_k_rate}]]
set r [close_timing [expr {$konst ? 3 : 6}]]
if {$konst && [lindex $r 0] < 0.0 && [lindex $r 0] > -0.030} { set r [close_timing 5] }
write_checkpoint -force "${outdir}/post_route.dcp"
if {$konst} { source soc_clock.tcl; best_soc_clock; write_checkpoint -force "${outdir}/post_route.dcp" }
source finish.tcl
