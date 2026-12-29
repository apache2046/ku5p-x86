# soc_clock.tcl - the SoC clock of a finished design: set_soc_clock <divider> gives the MMCM another CLKOUT0_DIVIDE_F (VCO 1500 MHz) and every soc/konst.sv the matching number.
#   best_soc_clock: the fastest divider with which the routed design meets its timing (steps of 0.125: 171.4, 169.0, 166.7, 164.4, 162.2, 160.0, 157.9 MHz ...)
proc set_konst {name width value} {
  set n 0
  foreach u [get_cells -hier -filter "NAME =~ */$name || NAME == $name"] {
    for {set i 0} {$i < $width} {incr i} {
      set c [get_cells "$u/r_reg\[$i\]"]
      if {[llength $c] != 1} { error "konst $u: no flip-flop for bit $i" }
      set_property INIT "1'b[expr {($value >> $i) & 1}]" $c
    }
    incr n
  }
  if {$n == 0} { error "no konst with the name $name" }
  set back 0; foreach c [get_cells "$u/r_reg\[*\]"] { regexp {\[(\d+)\]$} $c - i; if {[string index [get_property INIT $c] end] == "1"} { set back [expr {$back | (1 << $i)}] } }
  if {$back != $value} { error "konst $name: $back instead of $value" }
  return $n
}
proc set_soc_clock {div} {
  set f [expr {1500.0e6 / $div}]; set rate [expr {int(floor($f + 0.5))}]
  set_property CLKOUT0_DIVIDE_F $div [get_cells u_soc_mmcm]
  set n [set_konst u_k_rate 28 $rate]
  set_konst u_k_mhz 16 [expr {$rate / 100000}]
  set_konst u_k_uart 12 [expr {($rate + 57600) / 115200}]
  foreach {k mhz w} {u_k_et0 25.175 32 u_k_et1 28.322 32 u_k_ref 14.31818 38} { set_konst $k $w [expr {entier(floor($mhz * 1.0e6 / $f * 4294967296.0 + 0.5))}] }
  puts [format ">>> [clock format [clock seconds]] SoC clock 1500 MHz / %s = %d Hz (%d copies of the rate), period %s" $div $rate $n [get_property PERIOD [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]]]
}
proc best_soc_clock {} {
  set old [get_property CLKOUT0_DIVIDE_F [get_cells u_soc_mmcm]]
  set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -group [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]]]
  # the slack follows the period: 1/1500 MHz = 0.6667 ns for a divider of 1
  set d [expr {ceil(($old - $w * 1.5) * 8.0 - 0.0001) / 8.0}]
  puts [format ">>> [clock format [clock seconds]] WNS %+.3f with the divider %s -> %s" $w $old $d]
  set_soc_clock $d
  while {[get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -group [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]]] < 0.0} { set d [expr {$d + 0.125}]; set_soc_clock $d }
  return $d
}
# what a konst really holds in this design; all its copies have to agree
proc konst_value {name width} {
  set r {}
  foreach u [get_cells -hier -filter "NAME =~ */$name || NAME == $name"] {
    set v 0; for {set i [expr {$width - 1}]} {$i >= 0} {incr i -1} { set b [string index [get_property INIT [lindex [get_cells "$u/r_reg\[$i\]"] 0]] end]; if {$b ne "0" && $b ne "1"} { error "konst $u: bit $i is $b" }; set v [expr {$v * 2 + $b}] }
    lappend r $v
  }
  if {[llength [lsort -unique $r]] != 1} { error "konst $name: $r" }
  return [lindex $r 0]
}
# design_sheet <file> <files>: divider and rate of the design in memory, and the checksums of what was written from it: tools/lab/sim/mkrelease.py takes nothing that does not belong together
proc design_sheet {file files} {
  set o [open $file w]; puts $o "DIVIDER [get_property CLKOUT0_DIVIDE_F [get_cells u_soc_mmcm]]"; puts $o "RATE [konst_value u_k_rate 28]"
  foreach f $files { puts $o "SHA256 [lindex [exec sha256sum $f] 0] [file tail $f]" }
  puts $o END; close $o
}
