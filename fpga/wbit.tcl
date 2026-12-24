# wbit.tcl - only the bitstream of a routed checkpoint, for tests on the board whatever its timing is: IN_DCP=out_pc_soc/post_route.dcp NOSNAP=1 TCL=wbit.tcl LOG=wbit fpga/snap_build.sh <tag>
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 4}]
open_checkpoint $::env(IN_DCP)
set p [get_timing_paths -delay_type max -max_paths 1]; set h [get_timing_paths -delay_type min -max_paths 1]
puts [format ">>> [clock format [clock seconds]] WNS=%+.3f WHS=%+.3f" [get_property SLACK $p] [get_property SLACK $h]]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force out_pc_soc/ku5p_x86_pc_soc.bit
puts ">>> [clock format [clock seconds]] BITSTREAM READY"
