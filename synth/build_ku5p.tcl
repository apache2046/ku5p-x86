# ============================================================================
# build_ku5p.tcl — Vivado 2025.2 Out-of-Context Synth + Floorplanned P&R
# Target FPGA: xcku5p-ffvb676-2-i (AMD/Xilinx Kintex UltraScale+ XCKU5P)
# ============================================================================
set part "xcku5p-ffvb676-2-i"
set outdir "out_v56"
file mkdir $outdir

# Keep synth at 2 threads (plenty of RAM in 23.4 GiB Colima VM)
set_param general.maxThreads 2
set_param synth.maxThreads 2

set rtl_files [list \
  ../rtl/x86_k62_pkg.sv \
  ../rtl/int_alu.sv \
  ../rtl/int_muldiv.sv \
  ../rtl/bpu.sv \
  ../rtl/l1i_cache.sv \
  ../rtl/l1d_cache.sv \
  ../rtl/l2_uram_cache.sv \
  ../rtl/x87_expand.sv \
  ../rtl/x87_divsqrt_rom.sv \
  ../rtl/x87_trans_rom.sv \
  ../rtl/mmx_unit.sv \
  ../rtl/x87_trans.sv \
  ../rtl/x87_fpu.sv \
  ../rtl/lsu.sv \
  ../rtl/x86_len_dec.sv \
  ../rtl/x86_uop_dec.sv \
  ../rtl/ucode_seq.sv \
  ../rtl/uop_cache.sv \
  ../rtl/fetch_decode.sv \
  ../rtl/sys_unit.sv \
  ../rtl/mmu_tlb.sv \
  ../rtl/free_ring.sv \
  ../rtl/free_ring.sv \
  ../rtl/ooo_backend.sv \
  ../rtl/x86_k62_top.sv \
]

foreach f $rtl_files {
  read_verilog -sv $f
}
read_xdc k62_ku5p.xdc

# Use -no_timing_driven in synth_design to avoid Vivado 2025.2's single-thread pre-placement
# Timing Optimization hill-climbing blowup (>3h on v5.6's balanced 135k-LUT netlist).
# All timing-driven LUT remapping, replication, rewiring, and critical-cell optimization
# are performed with real physical delays by 4-thread opt_design (ExploreWithRemap) +
# 7-Pblock place_design + double phys_opt_design (AggressiveExplore) + route_design!
puts ">>> [clock format [clock seconds]] Starting synth_design (OOC, rebuilt w/ top keep_hierarchy, -no_timing_driven)..."
synth_design -top x86_k62_top -part $part -mode out_of_context -flatten_hierarchy rebuilt -directive Default -no_timing_driven
report_utilization -file $outdir/synth_util.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file $outdir/synth_hier.rpt
report_timing_summary -max_paths 20 -file $outdir/synth_timing.rpt
write_checkpoint -force $outdir/post_synth.dcp

puts ">>> Per-module post-synth reg-to-reg timing summary:"
foreach m {u_bpu u_l1i u_l1d u_l2 u_fe u_be u_lsu u_muldiv u_fpu} {
  set p [get_timing_paths -from [get_cells -hier -filter "NAME =~ ${m}/* && IS_SEQUENTIAL"] -to [all_registers] -max_paths 1 -quiet]
  if {[llength $p] > 0} {
    puts [format "  %-10s slack=%+7.3f ns  data=%6.3f ns  lvl=%2d  %s -> %s" \
      $m [get_property SLACK $p] [get_property DATAPATH_DELAY $p] [get_property LOGIC_LEVELS $p] \
      [get_property STARTPOINT_PIN $p] [get_property ENDPOINT_PIN $p]]
  }
}

set wns_synth [get_property SLACK [get_timing_paths -max_paths 1]]
puts [format ">>> Overall post-synth WNS = %+.3f ns" $wns_synth]

# Apply LLM-guided 7-Pblock Floorplan post-synth (top-level u_* boundaries kept clean!)
puts ">>> [clock format [clock seconds]] Applying 7-Pblock XCKU5P floorplan..."
read_xdc k62_ku5p_pblocks.xdc
foreach pb [get_pblocks] {
  set cnt [llength [get_cells -of_objects $pb -quiet]]
  puts [format "  Pblock %-15s cells=%d  ranges=%s" [get_property NAME $pb] $cnt [get_property GRID_RANGES $pb]]
}

set_param general.maxThreads 4
puts ">>> [clock format [clock seconds]] Starting opt_design (ExploreWithRemap)..."
opt_design -directive ExploreWithRemap
set wns_opt [get_property SLACK [get_timing_paths -max_paths 1]]
puts [format ">>> Post-opt WNS = %+.3f ns" $wns_opt]
if {$wns_opt < -1.500} {
  puts ">>> Post-opt WNS < -1.500 ns; stopping before P&R so RTL critical paths can be fixed first!"
  exit 0
}

puts ">>> [clock format [clock seconds]] Starting place_design (AltSpreadLogic_medium)..."
place_design -directive AltSpreadLogic_medium
set wns_place [get_property SLACK [get_timing_paths -max_paths 1]]
puts [format ">>> Post-place WNS = %+.3f ns" $wns_place]
write_checkpoint -force $outdir/post_place.dcp

puts ">>> [clock format [clock seconds]] Starting phys_opt_design (AggressiveExplore)..."
phys_opt_design -directive AggressiveExplore
set wns_pre [get_property SLACK [get_timing_paths -max_paths 1]]
puts [format ">>> Post-phys_opt (pre-route) WNS = %+.3f ns" $wns_pre]

puts ">>> [clock format [clock seconds]] Starting route_design (Explore)..."
route_design -directive Explore
set wns_rt [get_property SLACK [get_timing_paths -max_paths 1]]
puts [format ">>> Post-route WNS = %+.3f ns" $wns_rt]

puts ">>> [clock format [clock seconds]] Starting phys_opt_design post-route (AggressiveExplore)..."
phys_opt_design -directive AggressiveExplore
set wns_now [get_property SLACK [get_timing_paths -max_paths 1]]
puts [format ">>> Post-route phys_opt WNS = %+.3f ns" $wns_now]

if {$wns_now < 0.0} {
  puts ">>> [clock format [clock seconds]] Running post-route TNS cleanup + Explore phys_opt..."
  route_design -tns_cleanup
  phys_opt_design -directive Explore
  set wns_now [get_property SLACK [get_timing_paths -max_paths 1]]
  puts [format ">>> Post-cleanup WNS = %+.3f ns" $wns_now]
}

report_utilization -file $outdir/route_util.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file $outdir/route_hier.rpt
report_timing_summary -max_paths 25 -nworst 1 -file $outdir/route_timing.rpt
report_timing -from [all_registers] -to [all_registers] -max_paths 25 -nworst 1 \
  -path_type full_clock_expanded -file $outdir/route_reg2reg.rpt
report_ram_utilization -file $outdir/route_ram.rpt
write_checkpoint -force $outdir/post_route.dcp

puts ">>> Per-module post-route reg-to-reg timing summary:"
foreach m {u_bpu u_l1i u_l1d u_l2 u_fe u_be u_lsu u_muldiv u_fpu} {
  set p [get_timing_paths -from [get_cells -hier -filter "NAME =~ ${m}/* && IS_SEQUENTIAL"] -to [all_registers] -max_paths 1 -quiet]
  if {[llength $p] > 0} {
    puts [format "  %-10s slack=%+7.3f ns  data=%6.3f ns  lvl=%2d  %s -> %s" \
      $m [get_property SLACK $p] [get_property DATAPATH_DELAY $p] [get_property LOGIC_LEVELS $p] \
      [get_property STARTPOINT_PIN $p] [get_property ENDPOINT_PIN $p]]
  }
}
puts ">>> [clock format [clock seconds]] Build complete!"
