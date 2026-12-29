# ptr_bits.tcl - every bit of every pointer that goes to another clock in Gray code: is it really under a set_bus_skew of atk_ku5_pc.xdc? A constraint is made with patterns of names; when the synthesis gives a register another name
# (it joins the top bit of a Gray code with that of the binary pointer) a bit drops out, and neither Vivado nor report_bus_skew says so. For the design in memory:
#   source ptr_bits.tcl; ptr_bits <report> [<xdc>]        the report goes to tools/lab/sim/mkrelease.py, which refuses a design with an uncovered bit
proc ptr_bits {file {xdc atk_ku5_pc.xdc}} {
  set f [open $xdc]; set t [read $f]; close $f
  set out [open $file w]; set bad 0; set n 0; set bits 0; array set seen {}
  foreach {- from to limit} [regexp -all -inline -line {^set_bus_skew\s+-from\s+(\[.*\])\s+-to\s+(\[.*\])\s+([0-9.]+)\s*$} $t] {
    incr n; set F [uplevel #0 [list subst $from]]; set T [uplevel #0 [list subst $to]]; array unset ok; foreach c $F { set ok([get_property NAME $c]) 1 }
    if {![llength $F] || ![llength $T]} { puts $out "EMPTY $n $limit: [llength $F] senders, [llength $T] receivers: $to"; incr bad; continue }
    foreach c $T {
      set name [get_property NAME $c]; set seen($name) 1; incr bits
      set S [all_fanin -quiet -flat -startpoints_only -only_cells [get_pins -quiet "$name/D"]]
      if {[llength $S] != 1} { puts $out "SOURCES $n $limit $name: [llength $S] ($S)"; incr bad; continue }
      set s [get_property NAME $S]; if {[info exists ok($s)]} { puts $out "COVERED $n $limit $name <- $s" } else { puts $out "UNCOVERED $n $limit $name <- $s"; incr bad }
    }
  }
  # the first registers behind another clock, by the names that all queues use: none may be without a constraint
  foreach c [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ *_g_s1_ui_reg* || NAME =~ *_g_s1_soc_reg* || NAME =~ */wg1_reg* || NAME =~ */rg1_reg*)}] {
    set name [get_property NAME $c]; if {![info exists seen($name)]} { puts $out "UNCOVERED - - $name <- (no set_bus_skew at all)"; incr bad }
  }
  puts $out "POINTERS $n constraints, $bits bits, $bad wrong"; close $out
  puts ">>> pointers between clocks: $n constraints, $bits bits, $bad wrong"
}
