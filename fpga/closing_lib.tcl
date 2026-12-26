# closing_lib.tcl - used by build_ku5p_pc.tcl and closing.tcl
proc wns_now {} { return [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] }
proc whs_now {} { return [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]] }
# the worst pulse width slack (minimum period, too): registers in I/O blocks have a slower limit than those in slices
proc wpws_now {} { regexp {WPWS\(ns\)[^\n]*\n[^\n]*\n([^\n]*)} [report_timing_summary -no_detailed_paths -return_string] - l; return [lindex $l 8] }

# Up to n rounds of physical optimisation and re-routing of the nets it touched; {WNS WHS} at the end
proc close_timing {n} {
  set idle 0
  for {set i 1} {$i <= $n} {incr i} {
    set w [wns_now]
    if {$w >= 0.0} { break }
    set d [lindex {Explore AggressiveExplore} [expr {($i - 1) % 2}]]
    puts [format ">>> [clock format [clock seconds]] Post-route WNS=%+.3f ns -> round %d: phys_opt_design (%s), route_design -tns_cleanup..." $w $i $d]
    phys_opt_design -directive $d
    route_design -tns_cleanup
    if {[wns_now] <= $w + 0.002} { incr idle } else { set idle 0 }
    if {$idle >= 2} { break }
  }
  if {[whs_now] < 0.0} {
    puts [format ">>> [clock format [clock seconds]] Post-route WHS=%+.3f ns -> phys_opt_design -hold_fix..." [whs_now]]
    phys_opt_design -hold_fix
    route_design -tns_cleanup
  }
  return [list [wns_now] [whs_now]]
}

# One line for each of the worst paths of the SoC clock (slack, levels, start, end): to see what limits the clock
proc report_paths {f {n 4000} {lim 0.45}} {
  set h [open $f w]
  foreach p [get_timing_paths -delay_type max -max_paths $n -nworst 1 -slack_lesser_than $lim -group [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]] {
    puts $h "[get_property SLACK $p] [get_property LOGIC_LEVELS $p] [get_property DATAPATH_LOGIC_DELAY $p] [get_property DATAPATH_NET_DELAY $p] [get_property STARTPOINT_PIN $p] [get_property ENDPOINT_PIN $p]"
  }
  close $h
}
