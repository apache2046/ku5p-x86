# place_trial.tcl - one placement of out_pc_soc/post_opt.dcp, for choosing the best of several (tools/lab/sim/trials.py starts them):
#   PLACE_DIR=<directive> OVER=<ns the SoC clock is made tighter while placing> NOSNAP=1 TCL=place_trial.tcl LOG=trial_<directive> fpga/snap_build.sh <tag>
#   Place, physical optimisation, then the numbers without the extra ns: the line ">>> TRIAL ..."; checkpoint out_pc_soc/pl_<directive>.dcp
set outdir out_pc_soc
set_param general.maxThreads [expr {[info exists ::env(THREADS)] ? $::env(THREADS) : 4}]
set dir $::env(PLACE_DIR); set over [expr {[info exists ::env(OVER)] ? $::env(OVER) : 0.08}]
open_checkpoint "${outdir}/post_opt.dcp"
source closing_lib.tcl
# SOC_CLK_DIV_F: another clock than the one of the synthesis (designs with soc/konst.sv); the checkpoint is pl_<directive>_<divider>.dcp then
set sfx ""; if {[info exists ::env(SOC_CLK_DIV_F)] && $::env(SOC_CLK_DIV_F) ne ""} { source soc_clock.tcl; set_soc_clock $::env(SOC_CLK_DIV_F); set sfx "_$::env(SOC_CLK_DIV_F)" }
set soc [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]
if {$over > 0} { set_clock_uncertainty -setup $over $soc }
puts ">>> [clock format [clock seconds]] place_design ($dir), SoC clock $over ns tighter..."
place_design -directive $dir
puts [format ">>> [clock format [clock seconds]] placed: WNS=%+.3f; phys_opt_design (AggressiveExplore)..." [wns_now]]
phys_opt_design -directive AggressiveExplore
if {$over > 0} { set_clock_uncertainty -setup 0 $soc }
set tns 0.0; set n 0; foreach p [get_timing_paths -delay_type max -max_paths 20000 -nworst 1 -slack_lesser_than 0] { set tns [expr {$tns + [get_property SLACK $p]}]; incr n }
set cg [report_design_analysis -congestion -return_string]; set lv 0; foreach {- l} [regexp -all -inline {\|\s*(?:North|South|East|West)\s*\|\s*\S+\s*\|\s*(\d+)\s*\|} $cg] { if {$l > $lv} { set lv $l } }
write_checkpoint -force "${outdir}/pl_${dir}${sfx}.dcp"
report_paths "${outdir}/pl_${dir}${sfx}.rpt" 2000 0.3
puts [format ">>> TRIAL %s over=%.2f WNS=%+.3f TNS=%+.2f endpoints=%d congestion=%s   [clock format [clock seconds]]" $dir $over [wns_now] $tns $n $lv]
