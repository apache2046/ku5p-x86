# incr_trial.tcl - a small change of a version that is routed already: places and routes out_pc_soc/post_opt.dcp with that version as the reference (what is the same keeps its place and its wires):
#   IN_DCP=../../<older tag>/fpga/out_pc_soc/post_route.dcp OVER=0.04 NOSNAP=1 TCL=incr_trial.tcl LOG=incr fpga/snap_build.sh <tag>          result in out_incr, tools/lab/sim/adoptroute.py <tag> incr
set outdir out_incr; file mkdir $outdir
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
set over [expr {[info exists ::env(OVER)] ? $::env(OVER) : 0.04}]
open_checkpoint out_pc_soc/post_opt.dcp
source closing_lib.tcl
read_checkpoint -incremental -directive TimingClosure $::env(IN_DCP)
set soc [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]
if {$over > 0} { set_clock_uncertainty -setup $over $soc }
puts ">>> [clock format [clock seconds]] place_design with the reference $::env(IN_DCP)..."
place_design
report_incremental_reuse -file "${outdir}/reuse_place.rpt"
puts [format ">>> [clock format [clock seconds]] placed: WNS=%+.3f; phys_opt_design (AggressiveExplore)..." [wns_now]]
phys_opt_design -directive AggressiveExplore
if {$over > 0} { set_clock_uncertainty -setup 0 $soc }
write_checkpoint -force "${outdir}/pl_incr.dcp"
puts ">>> [clock format [clock seconds]] route_design, WNS=[wns_now]..."
route_design -directive Explore
report_incremental_reuse -file "${outdir}/reuse_route.rpt"
write_checkpoint -force "${outdir}/post_route.dcp"
set r [close_timing 3]
if {[lindex $r 0] < 0.0 && [lindex $r 0] > -0.030} { set r [close_timing 5] }
source soc_clock.tcl; best_soc_clock
write_checkpoint -force "${outdir}/post_route.dcp"
source finish.tcl
