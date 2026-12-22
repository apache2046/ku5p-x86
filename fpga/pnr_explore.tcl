# pnr_explore.tcl — place & route an existing out_pc_soc/post_opt.dcp at another SoC clock (SOC_CLK_DIV_F) and
# report what limits the frequency. Netlist only; the bitstream still needs SOC_CLK_RATE to match.
set out "out_pc_soc"; set tag "pnr"
if {[info exists ::env(SOC_CLK_DIV_F)] && $::env(SOC_CLK_DIV_F) ne ""} { append tag "_$::env(SOC_CLK_DIV_F)" }
set_param general.maxThreads [expr {[info exists ::env(THREADS)] && $::env(THREADS) ne "" ? $::env(THREADS) : 8}]
open_checkpoint $out/post_opt.dcp
if {[info exists ::env(SOC_CLK_DIV_F)] && $::env(SOC_CLK_DIV_F) ne ""} {
  set m [get_cells -hier -filter {REF_NAME == MMCME4_ADV && NAME !~ *ddr4*}]
  foreach c $m { puts ">>> MMCM $c CLKOUT0_DIVIDE_F=[get_property CLKOUT0_DIVIDE_F $c] MULT=[get_property CLKFBOUT_MULT_F $c]" }
  foreach c $m { if {[get_property CLKOUT0_DIVIDE_F $c] == 9.375} { set_property CLKOUT0_DIVIDE_F $::env(SOC_CLK_DIV_F) $c; puts ">>> set $c -> $::env(SOC_CLK_DIV_F)" } }
}
report_clocks -file $out/${tag}_clocks.rpt
set pd [expr {[info exists ::env(PLACE_DIR)] && $::env(PLACE_DIR) ne "" ? $::env(PLACE_DIR) : "AltSpreadLogic_high"}]
puts ">>> [clock format [clock seconds]] place_design $pd"; place_design -directive $pd
report_timing_summary -delay_type max -max_paths 30 -file $out/${tag}_place_timing.rpt
puts ">>> [clock format [clock seconds]] phys_opt_design"; phys_opt_design -directive AggressiveExplore
write_checkpoint -force $out/${tag}_place.dcp
puts ">>> [clock format [clock seconds]] route_design"; route_design -directive Explore
puts ">>> [clock format [clock seconds]] post-route phys_opt"; phys_opt_design -directive AggressiveExplore
report_timing_summary -delay_type min_max -max_paths 10 -file $out/${tag}_route_timing.rpt
report_timing -delay_type max -max_paths 400 -nworst 1 -unique_pins -sort_by slack -path_type summary -file $out/${tag}_paths.rpt
report_timing -delay_type max -max_paths 60 -nworst 1 -unique_pins -sort_by slack -file $out/${tag}_paths_full.rpt
report_utilization -file $out/${tag}_util.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file $out/${tag}_hier.rpt
write_checkpoint -force $out/${tag}_route.dcp
puts ">>> [clock format [clock seconds]] done WNS=[get_property SLACK [get_timing_paths -max_paths 1 -setup]] WHS=[get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
