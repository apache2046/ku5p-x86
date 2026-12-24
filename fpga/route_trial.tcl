# route_trial.tcl - route the chosen placement: IN_DCP=out_pc_soc/pl_<directive>.dcp NOSNAP=1 TCL=route_trial.tcl fpga/snap_build.sh <tag>; then rounds of closing, reports, bitstream (always written; the log says whether the timing is met)
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
open_checkpoint $::env(IN_DCP)
source closing_lib.tcl
puts ">>> [clock format [clock seconds]] route_design (Explore) of $::env(IN_DCP), WNS=[wns_now]..."
route_design -directive Explore
write_checkpoint -force "${outdir}/post_route.dcp"
set r [close_timing 6]
write_checkpoint -force "${outdir}/post_route.dcp"
source finish.tcl
