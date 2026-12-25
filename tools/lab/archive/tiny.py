"""tiny.py <tag> <new tag> <vm> <threads>: the last picoseconds of a routed build: single steps of the post-route optimization, one after the other, each followed by the timing; writes checkpoint, reports and bitstream when
setup and hold are met (or when it got better, as ..._tiny.bit)"""
import os, shutil, subprocess, sys
from ku import *
tag, new, vm, th = sys.argv[1:5]; A, D = f'{W}/.build/{tag}/fpga', f'{W}/.build/{new}/fpga'; shutil.rmtree(os.path.dirname(D), ignore_errors=True); os.makedirs(D + '/out_pc_soc'); os.link(A + '/out_pc_soc/post_route.dcp', D + '/in.dcp'); shutil.copy(f'{W}/.build/{tag}/REV.txt', f'{W}/.build/{new}/REV.txt')
for f in ('closing_lib.tcl',): shutil.copy(f'{A}/{f}', D)
open(D + '/tiny.tcl', 'w').write(r'''
set_param general.maxThreads ''' + th + r'''
proc wns {} { return [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] }
proc whs {} { return [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]] }
proc say {w} { puts [format ">>> [clock format [clock seconds]] %s: WNS=%+.4f WHS=%+.4f failing=%d" $w [wns] [whs] [llength [get_timing_paths -delay_type max -max_paths 1000 -slack_lesser_than 0]]] }
open_checkpoint in.dcp
say "start"
foreach s {{phys_opt_design -routing_opt} {phys_opt_design -clock_opt} {phys_opt_design -critical_pin_opt} {phys_opt_design -rewire} {phys_opt_design -lut_opt} {phys_opt_design -placement_opt} {phys_opt_design -critical_cell_opt} {nets} {phys_opt_design -directive AggressiveFanoutOpt}} {
  if {[wns] >= 0.0 && [whs] >= 0.0} { break }
  if {$s eq "nets"} {
    set n [get_nets -quiet -of_objects [get_timing_paths -delay_type max -max_paths 200 -nworst 1 -slack_lesser_than 0.002]]
    if {[catch {route_design -unroute -nets $n; route_design -nets $n -delay; route_design -tns_cleanup} e]} { puts ">>> nets: $e" }
  } else {
    if {[catch {eval $s} e]} { puts ">>> $s: $e" }
    if {[report_route_status -return_string] ne "" && [llength [get_nets -quiet -hier -filter {ROUTE_STATUS == UNROUTED || ROUTE_STATUS == PARTIAL}]] > 0} { route_design }
  }
  say $s
}
say "end"
write_checkpoint -force out_pc_soc/post_route.dcp
report_route_status -file out_pc_soc/route_status.rpt
report_utilization -file out_pc_soc/route_util.rpt
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 20 -file out_pc_soc/route_timing.rpt
report_drc -file out_pc_soc/drc.rpt
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force [expr {[wns] >= 0.0 && [whs] >= 0.0 ? "out_pc_soc/ku5p_x86_pc_soc.bit" : "out_pc_soc/ku5p_x86_pc_soc_tiny.bit"}]
puts ">>> done"
''')
r = subprocess.run([W + '/fpga/snap_build.sh', new], cwd=W, env={**os.environ, 'VM': vm, 'TCL': 'tiny.tcl', 'NOSNAP': '1'}, capture_output=True, text=True)
print('\n'.join(l.rstrip()[:170] for l in open(f'{W}/.build/{new}/vivado_tiny.log', errors='replace') if l.startswith('>>>') or l.startswith('ERROR') or l.startswith('exit')))
