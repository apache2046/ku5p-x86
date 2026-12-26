# vd_cdc.tcl - the queues of the Voodoo between two clocks in the routed design: skew of the bits of each Gray pointer (must be below one period of its sender), delay of the data (written two clocks of the reader before it is used); nothing is written
set_param general.maxThreads 4
open_checkpoint out_pc_soc/post_route.dcp
set T 6.0
foreach {f wp rp} {u_voodoo/u_hq 6.08 10.0  u_voodoo/u_ans 10.0 6.08  u_voodoo/u_vq 10.0 6.08  u_voodoo/u_mem/u_cq 10.0 4.0  u_voodoo/u_mem/u_aq 4.0 10.0} {
  foreach {a b p} [list wg wg1 $wp rg rg1 $rp] {
    set A [get_cells -quiet -hier -filter "IS_SEQUENTIAL && NAME =~ $f/${a}_reg*"]; set B [get_cells -quiet -hier -filter "IS_SEQUENTIAL && NAME =~ $f/${b}_reg*"]
    set lo 99.0; set hi 0.0; set n 0
    foreach d $B {
      set pin [get_pins $d/D]; set net [get_nets -of $pin]; set drv [get_pins -quiet -leaf -of $net -filter {DIRECTION == OUT}]
      set dl [get_property -quiet SLOW_MAX [get_net_delays -quiet -of $net -to $pin]]
      if {$dl eq ""} { puts ">>> $f $b: no delay for $d"; continue }
      set dl [expr {$dl / 1000.0}]; if {$dl < $lo} { set lo $dl }; if {$dl > $hi} { set hi $dl }; incr n
    }
    puts [format ">>> %-24s %s->%-3s %d + %d registers, %d nets, delay %.3f .. %.3f ns, skew %.3f of %.2f ns  %s" $f $a $b [llength $A] [llength $B] $n $lo $hi [expr {$hi - $lo}] $p [expr {$n > 0 && $n == [llength $B] && $hi - $lo < $p - 0.5 ? "ok" : "LOOK"}]]
  }
}
foreach s {s_rst s_mem s_i0 s_i2 s_act} { puts ">>> u_voodoo/$s: [llength [get_cells -quiet -hier -filter "NAME =~ u_voodoo/${s}_reg*"]] registers, ASYNC_REG [lsort -unique [get_property ASYNC_REG [get_cells -quiet -hier -filter "NAME =~ u_voodoo/${s}_reg*"]]]" }
report_cdc -quiet -from [get_clocks -of [get_pins u_soc_mmcm/CLKOUT2]] -file out_pc_soc/vd_cdc_from.rpt
report_cdc -quiet -to [get_clocks -of [get_pins u_soc_mmcm/CLKOUT2]] -file out_pc_soc/vd_cdc_to.rpt
foreach g [get_clocks] { set p [get_timing_paths -quiet -group $g -max_paths 1]; if {$p ne ""} { puts [format ">>> clock %-28s period %.3f  slack %s" $g [get_property PERIOD $g] [get_property SLACK $p]] } }
puts ">>> CDC END"
