# lastmile.tcl - a routed design that misses the timing by some hundredths of a ns after closing.tcl: the steps of UG906 ("Last Mile"): NOSNAP=1 TCL=lastmile.tcl fpga/snap_build.sh <tag>
#   The result replaces post_route.dcp only if it is better.
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
open_checkpoint "${outdir}/post_route.dcp"
source closing_lib.tcl
set w0 [wns_now]; puts [format ">>> [clock format [clock seconds]] before: WNS=%+.3f WHS=%+.3f" $w0 [whs_now]]
if {[catch {phys_opt_design -clock_opt -retime -lut_opt} e]} { puts ">>> phys_opt_design -clock_opt -retime -lut_opt: $e" }
puts [format ">>> [clock format [clock seconds]] phys_opt_design (clock, retime, lut): WNS=%+.3f; place_design (LastMile)..." [wns_now]]
place_design -directive LastMile
puts [format ">>> [clock format [clock seconds]] placed again: WNS=%+.3f; phys_opt_design, route_design (Explore)..." [wns_now]]
phys_opt_design -directive Explore
route_design -directive Explore
puts [format ">>> [clock format [clock seconds]] routed: WNS=%+.3f WHS=%+.3f" [wns_now] [whs_now]]
set r [close_timing 5]
puts [format ">>> [clock format [clock seconds]] LASTMILE: WNS=%+.3f -> %+.3f, WHS=%+.3f" $w0 [lindex $r 0] [lindex $r 1]]
if {[lindex $r 0] > $w0} { write_checkpoint -force "${outdir}/post_route.dcp"; source finish.tcl }
