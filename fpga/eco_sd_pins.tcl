# eco_sd_pins.tcl - a routed design made before 2026-12-26 (s34c .. s34h): the registers at the pins of the microSD slot were in the I/O blocks of the HD bank (HDIOLOGIC: at least 8 ns a period), their
#   clock has 4 ns: pulse width violations, 7 end points. They move into free slices next to the pins, everything else stays; the lines are timed as before (sd_card.xdc).
#   NOSNAP=1 TCL=eco_sd_pins.tcl fpga/snap_build.sh <tag>. The sources have IOB = "FALSE" since then (soc/net/sd_phy.sv).
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 8}]
open_checkpoint "${outdir}/post_route.dcp"
source closing_lib.tcl
puts [format ">>> [clock format [clock seconds]] before: WNS=%+.3f WHS=%+.3f WPWS=%+.3f" [wns_now] [whs_now] [wpws_now]]
set free [get_sites -filter {SITE_TYPE =~ SLICE* && !IS_USED}]
puts ">>> [llength $free] free slices"
set todo [get_cells -hier -filter {(NAME =~ *u_sd_clock/* || NAME =~ *u_sd_command/*) && LOC =~ HDIOLOGIC*}]
foreach c $todo {
  set s [get_sites -of_objects $c]; set x [get_property RPM_X $s]; set y [get_property RPM_Y $s]; set best {}; set d 1e9
  foreach f $free { set e [expr {abs([get_property RPM_X $f] - $x) + abs([get_property RPM_Y $f] - $y)}]; if {$e < $d} { set d $e; set best $f } }
  set free [lsearch -all -inline -not -exact $free $best]
  set_property IOB FALSE $c
  unplace_cell $c
  place_cell $c "$best/AFF"
  puts ">>> $c: $s -> $best"
}
if {[llength $todo] == 0} { error "no register of the slot in an I/O block" }
route_design -preserve
puts [format ">>> [clock format [clock seconds]] moved and routed: WNS=%+.3f WHS=%+.3f WPWS=%+.3f" [wns_now] [whs_now] [wpws_now]]
set r [close_timing 6]
source soc_clock.tcl; best_soc_clock
write_checkpoint -force "${outdir}/post_route.dcp"
puts ">>> [regsub -all {\s+} [report_route_status -return_string] { }]"
foreach {n p} {in setup out setup} { set q [expr {$n eq "in" ? [list -from [get_ports {sd_cmd sd_dat[*]}]] : [list -to [get_ports {sd_cmd}]]}]; puts [format ">>> lines of the slot, %s: setup %+.3f, hold %+.3f" $n [get_property SLACK [get_timing_paths -delay_type max {*}$q]] [get_property SLACK [get_timing_paths -delay_type min {*}$q]]] }
source finish.tcl
