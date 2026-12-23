# dsp_check.tcl - after synth_design: DSP blocks in which Vivado has tied the C input to ones although it is part of the sum (then every result is one too low).
# Vivado 2025.2 does this when it makes a cascade of a multiplier and an adder of three operands (s3_accel, bitstream s13). dsp_bad > 0: do not use the netlist.
set dsp_bad 0
foreach d [get_cells -quiet -hier -filter {REF_NAME == DSP48E2}] {
  set ones 1
  foreach q [get_pins -quiet -filter {REF_PIN_NAME =~ C[*]} -of $d] {
    set n [get_nets -quiet -of $q]
    if {$n eq "" || [get_property TYPE $n] ne "POWER"} { set ones 0; break }
  }
  if {!$ones} { continue }
  set op ""
  foreach i {8 7 6 5 4 3 2} {
    set n [get_nets -quiet -of [get_pins -quiet $d/OPMODE[$i]]]
    append op [expr {$n eq "" ? "?" : [get_property TYPE $n] eq "POWER" ? "1" : [get_property TYPE $n] eq "GROUND" ? "0" : "?"}]
  }
  # W = 11, Z = 011 or Y = 11 select C ("?": not constant)
  set uses [expr {[regexp {^[1?][1?]} $op] || [regexp {^..[0?][1?][1?]} $op] || [regexp {[1?][1?]$} $op]}]
  set ce [get_nets -quiet -of [get_pins -quiet $d/CEC]]
  set rc [get_nets -quiet -of [get_pins -quiet $d/RSTC]]
  set held [expr {[get_property CREG $d] != 0 && (($ce ne "" && [get_property TYPE $ce] eq "GROUND") || ($rc ne "" && [get_property TYPE $rc] eq "POWER"))}]
  if {$uses && !$held} { puts ">>> WRONG DSP: $d adds C = -1 (OPMODE\[8:2\] $op, CREG [get_property CREG $d])"; incr dsp_bad }
}
puts ">>> dsp_check: $dsp_bad wrong DSP blocks"
