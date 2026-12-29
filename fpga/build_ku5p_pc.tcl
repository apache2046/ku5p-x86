# ==============================================================================
# build_ku5p_pc.tcl — Vivado 2025.2 Full Standalone ku5p-x86 PC SoC Bitstream
# Target: ALIENTEK ATK-KU5 (xcku5p-ffvb676-2-i)
#   - ku5p-x86 Superscalar OoO x86-32 + ext80 x87 + PIPT MMU + 1 MiB URAM L2
#   - S3 Trio64V+ PCI GPU (4 MiB in DDR4, the first also in URAM) + 3dfx Voodoo (zSST, 125 MHz) + 1280x720p60 HDMI Video & 48kHz Audio
#   - Sound Blaster 16 + OPL3 FM + IBM PC/AT Chipset + Primary ATA/IDE
#   - Pure-RTL Gigabit Ethernet RGMII UDP: disk image kept in DDR4 (or from a microSD card) + HID + Console
#   - Physical J16 PS/2 Open-Drain Dual-Mux + 2 GB DDR4 MIG (128 MiB guest RAM)
#
# Run in fpga/, after regen_ddr4_2025.tcl:  vivado -mode batch -source build_ku5p_pc.tcl      (settings by environment variables; the releases: tools/lab/sim/build.py, trials.py)
# ==============================================================================
set part "xcku5p-ffvb676-2-i"
set repo ".."
set outdir [expr {[info exists ::env(OUT_DIR)] && $::env(OUT_DIR) ne "" ? $::env(OUT_DIR) : "out_pc_soc"}]
file mkdir $outdir

# Optional fast-debug mode (FAST_DBG=1 -> 80.00 MHz + RuntimeOptimized/Quick for rapid bring-up)
set fast_dbg [expr {[info exists ::env(FAST_DBG)] && $::env(FAST_DBG) ne "0" && $::env(FAST_DBG) ne ""}]
if {$fast_dbg} {
  set soc_mult [expr {[info exists ::env(SOC_CLK_MULT_F)] ? $::env(SOC_CLK_MULT_F) : "30.0"}]
  set soc_div  [expr {[info exists ::env(SOC_CLK_DIV_F)]  ? $::env(SOC_CLK_DIV_F)  : "18.75"}]
  set soc_aud  [expr {[info exists ::env(SOC_AUD_DIV)]    ? $::env(SOC_AUD_DIV)    : "61"}]
  set soc_rate [expr {[info exists ::env(SOC_CLK_RATE)]   ? $::env(SOC_CLK_RATE)   : "80000000"}]
  set incr_dcp [expr {[info exists ::env(INCR_DCP)]       ? $::env(INCR_DCP)       :
                      ([info exists ::env(PROG)] && $::env(PROG) eq "INCR_REF" && [file exists "${outdir}/ref_v64_160m.dcp"]) ? "${outdir}/ref_v64_160m.dcp" : ""}]
} else {
  set soc_mult [expr {[info exists ::env(SOC_CLK_MULT_F)] ? $::env(SOC_CLK_MULT_F) : "30.0"}]
  set soc_div  [expr {[info exists ::env(SOC_CLK_DIV_F)]  ? $::env(SOC_CLK_DIV_F)  : "9.375"}]
  set soc_aud  [expr {[info exists ::env(SOC_AUD_DIV)]    ? $::env(SOC_AUD_DIV)    : "61"}]
  set soc_rate [expr {[info exists ::env(SOC_CLK_RATE)]   ? $::env(SOC_CLK_RATE)   : "160000000"}]
  set incr_dcp [expr {[info exists ::env(INCR_DCP)]       ? $::env(INCR_DCP)       :
                      ([info exists ::env(PROG)] && $::env(PROG) eq "INCR_REF" && [file exists "${outdir}/ref_v64_160m.dcp"]) ? "${outdir}/ref_v64_160m.dcp" : ""}]
}

set resume_opt   [expr {[info exists ::env(PROG)] && ($::env(PROG) eq "INCR_OPT" || $::env(PROG) eq "CLEAN_OPT")}]
set resume_synth [expr {([info exists ::env(RESUME_SYNTH)] && $::env(RESUME_SYNTH) ne "0" && $::env(RESUME_SYNTH) ne "") ||
                        ([info exists ::env(PROG)] && $::env(PROG) eq "RESUME_SYNTH")}]
if {$resume_opt && [file exists "${outdir}/post_opt.dcp"]} {
  puts ">>> [clock format [clock seconds]] PROG=$::env(PROG): Opening existing ${outdir}/post_opt.dcp..."
  open_checkpoint "${outdir}/post_opt.dcp"
  if {$::env(PROG) eq "INCR_OPT" && $incr_dcp eq "" && [file exists "${outdir}/ref_prev_122m.dcp"]} {
    set incr_dcp "${outdir}/ref_prev_122m.dcp"
  }
} elseif {$resume_synth && [file exists "${outdir}/post_synth.dcp"]} {
  puts ">>> [clock format [clock seconds]] RESUME_SYNTH=1: Opening existing ${outdir}/post_synth.dcp..."
  open_checkpoint "${outdir}/post_synth.dcp"
} else {
  set_param general.maxThreads 8
  set_param synth.maxThreads 4
  set_part $part

  puts ">>> [clock format [clock seconds]] Reading ku5p-x86 Standalone PC SoC RTL (SOC_CLK_DIV_F=${soc_div}, rate=${soc_rate})..."

  # Read all core + chipset + S3 + SoC sources from soc_files.f (preserving exact order)
  set fp [open "${repo}/soc/soc_files.f" r]
  while {[gets $fp line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string match "//*" $line]} continue
    set fpath "${repo}/${line}"
    read_verilog -sv $fpath
  }
  close $fp

  # HDMI 1.4b Video + Audio Data-Island + UltraScale+ OSERDESE3 TMDS Pads
  read_verilog "${repo}/soc/vendor/hdmi/asyn_rst_syn.v"
  read_verilog "${repo}/soc/vendor/hdmi/dvi_encoder.v"
  read_verilog "${repo}/soc/vendor/hdmi/serializer_10_to_1.v"
  read_verilog -sv "${repo}/soc/vendor/hdmi/hdl_util/audio_info_frame.sv"
  read_verilog -sv "${repo}/soc/vendor/hdmi/hdl_util/audio_sample_packet.sv"
  read_verilog -sv "${repo}/soc/vendor/hdmi/hdl_util/auxiliary_video_information_info_frame.sv"
  read_verilog -sv "${repo}/soc/vendor/hdmi/hdl_util/packet_assembler.sv"
  read_verilog -sv "${repo}/soc/vendor/hdmi/hdmi_packets.sv"
  read_verilog -sv "${repo}/soc/vendor/hdmi/hdmi_tx_pads.sv"
  read_verilog -sv "${repo}/soc/pc_hdmi_av.sv"

  # Gigabit Ethernet RGMII PHY + Pure-RTL UDP Disk/HID Client + PCF8563 RTC + DDR4 Bridge + ATK-KU5 Top
  read_verilog -sv "${repo}/soc/net/rgmii_phy_ku5p.sv"
  read_verilog -sv "${repo}/soc/net/ku5_net.sv"
  read_verilog -sv "${repo}/soc/net/ku5_store.sv"
  read_verilog -sv "${repo}/soc/net/sd_phy.sv"
  read_verilog -sv "${repo}/soc/net/sd_reader.sv"
  read_verilog -sv "${repo}/soc/net/ku5_card.sv"
  read_verilog -sv "${repo}/soc/net/ku5_link.sv"
  read_verilog -sv "${repo}/soc/pcf8563_rtc_bridge.sv"
  read_verilog -sv "${repo}/soc/ku5p_ddr4_bridge.sv"
  read_verilog -sv "${repo}/soc/vid_mem_port.sv"
  # Voodoo Graphics (zSST)
  read_verilog -sv "${repo}/soc/vendor/zsst/sst1_pkg.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/generated/sst1_regs_pkg.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/generated/sst1_tmu_tables_pkg.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/sst1_core.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/sst1_device.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/sst1_perf_counters.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/sst1_byte_ram.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/frontend/sst1_addr_decode.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/frontend/sst1_float_to_fixed.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/frontend/sst1_frontend.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/frontend/sst1_pci_fifo.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/frontend/sst1_regfile.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/fbi/sst1_fb_cache.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/fbi/sst1_fb_write_combine.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/fbi/sst1_fbi.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/fbi/sst1_pixel_pipeline.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/fbi/sst1_spans.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_texel_decode.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_texture_address.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_texture_cache.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_texture_cache_ram.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_texture_combine.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_texture_layout.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_tmu.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/tmu/sst1_tmu_front_staged.sv"
  read_verilog -sv "${repo}/soc/vendor/zsst/video/sst1_video_control.sv"
  read_verilog -sv "${repo}/soc/voodoo/voodoo_mem.sv"
  read_verilog -sv "${repo}/soc/voodoo/voodoo_card.sv"
  read_verilog -sv "${repo}/soc/ku5p_pc_top.sv"

  # Vivado 2025.2-regenerated ATK-KU5 DDR4 MIG OOC checkpoint + official MIG XDC
  puts ">>> Reading Vivado 2025.2 ddr4_0 OOC checkpoint + XDC..."
  read_checkpoint "${repo}/fpga/ip/ddr4_0/ddr4_0.dcp"
  set ddr4_xdc [glob -nocomplain "${repo}/fpga/ip/ddr4_0/par/*ddr4*.xdc" "${repo}/fpga/ip/ddr4_0/ddr4_0.xdc"]
  foreach x $ddr4_xdc {
    puts "    read_xdc -ref ddr4_0 $x"
    read_xdc -ref ddr4_0 $x
  }

  read_xdc "${repo}/fpga/atk_ku5_pc.xdc"
  read_xdc "${repo}/fpga/sd_card.xdc"

  # v6.4: Compact -no_timing_driven synthesis (AreaOptimized_high cuts ~4-8K LUTs; with the Voodoo the design uses 85 % of the KU5P, about the most that can be routed)
  set synth_dir [expr {[info exists ::env(SYNTH_DIR)] && $::env(SYNTH_DIR) ne "" ? $::env(SYNTH_DIR) :
                       ([info exists ::env(PROG)] && $::env(PROG) eq "SYNTH_DEF") ? "Default" : "AreaOptimized_high"}]
  puts ">>> [clock format [clock seconds]] Starting synth_design (ku5p_pc_top, dir=${synth_dir}, M=${soc_mult}, DIV=${soc_div}, AUD=${soc_aud}, rate=${soc_rate})..."
  synth_design -top ku5p_pc_top -part $part -flatten_hierarchy rebuilt -directive $synth_dir -no_timing_driven \
    -generic SOC_CLK_MULT_F=$soc_mult \
    -generic SOC_CLK_DIV_F=$soc_div \
    -generic SOC_AUD_DIV=$soc_aud \
    -generic SOC_CLK_RATE=$soc_rate

  report_utilization -file "${outdir}/synth_util.rpt"
  report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/synth_hier.rpt"
  report_timing_summary -delay_type max -max_paths 20 -file "${outdir}/synth_timing.rpt"
  write_checkpoint -force "${outdir}/post_synth.dcp"
  # Vivado sometimes makes DSP cascades that add a constant -1: stop before hours of placement
  source dsp_check.tcl
  if {$dsp_bad > 0} { puts "ERROR: $dsp_bad DSP blocks give wrong results (see dsp_check.tcl): keep the sums behind the multiplier out of the DSP blocks"; exit 3 }
}

set_param general.maxThreads 8
if {!$resume_opt} {
  if {$fast_dbg} {
    puts ">>> [clock format [clock seconds]] FAST_DBG=1: Running opt_design (RuntimeOptimized)..."
    opt_design -directive RuntimeOptimized
  } else {
    puts ">>> [clock format [clock seconds]] Running opt_design (ExploreArea)..."
    opt_design -directive ExploreArea
  }
  report_utilization -file "${outdir}/opt_util.rpt"
  report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/opt_hier.rpt"
  write_checkpoint -force "${outdir}/post_opt.dcp"
}

if {([info exists ::env(SYNTH_ONLY)] && $::env(SYNTH_ONLY) ne "0" && $::env(SYNTH_ONLY) ne "") ||
    ([info exists ::env(PROG)] && ($::env(PROG) eq "SYNTH_AREA" || $::env(PROG) eq "SYNTH_DEF"))} {
  puts ">>> [clock format [clock seconds]] SYNTH_ONLY/PROG=$::env(PROG): Stopping after opt_design."
  return
}

if {$fast_dbg} {
  if {$incr_dcp ne "" && [file exists $incr_dcp]} {
    puts ">>> [clock format [clock seconds]] FAST_DBG=1: Loading incremental reference checkpoint: $incr_dcp"
    read_checkpoint -incremental $incr_dcp
    puts ">>> [clock format [clock seconds]] FAST_DBG=1: Running incremental place_design..."
    if {[catch {place_design} err]} {
      puts ">>> WARNING: Incremental place_design failed ($err) — reloading post_opt.dcp for clean RuntimeOptimized placement..."
      close_design
      open_checkpoint "${outdir}/post_opt.dcp"
      place_design -directive RuntimeOptimized
      write_checkpoint -force "${outdir}/post_place.dcp"
      route_design -directive RuntimeOptimized
    } else {
      write_checkpoint -force "${outdir}/post_place.dcp"
      puts ">>> [clock format [clock seconds]] FAST_DBG=1: Running incremental route_design..."
      route_design
    }
  } else {
    puts ">>> [clock format [clock seconds]] FAST_DBG=1: Running place_design (RuntimeOptimized)..."
    place_design -directive RuntimeOptimized
    write_checkpoint -force "${outdir}/post_place.dcp"
    puts ">>> [clock format [clock seconds]] FAST_DBG=1: Running route_design (RuntimeOptimized)..."
    route_design -directive RuntimeOptimized
  }
  set whs_f [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
  set wns_f [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
  if {$wns_f < 0.0} {
    puts [format ">>> FAST_DBG=1 timing WNS=%+.3f WHS=%+.3f -> running phys_opt_design -directive Explore..." $wns_f $whs_f]
    phys_opt_design -directive Explore
    route_design -tns_cleanup
    set whs_f [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
  }
  if {$whs_f < 0.0} {
    puts [format ">>> FAST_DBG=1 hold WHS=%+.3f -> running phys_opt_design -hold_fix..." $whs_f]
    phys_opt_design -hold_fix
    route_design -tns_cleanup
  }
  write_checkpoint -force "${outdir}/post_route.dcp"
} elseif {$incr_dcp ne "" && [file exists $incr_dcp]} {
  puts ">>> [clock format [clock seconds]] Loading incremental reference checkpoint: $incr_dcp"
  read_checkpoint -incremental $incr_dcp
  puts ">>> [clock format [clock seconds]] Running incremental place_design..."
  if {[catch {place_design} err]} {
    puts ">>> WARNING: Incremental place_design failed ($err) — reloading post_opt.dcp for clean AltSpreadLogic_high placement..."
    close_design
    open_checkpoint "${outdir}/post_opt.dcp"
    place_design -directive AltSpreadLogic_high
    write_checkpoint -force "${outdir}/post_place.dcp"
    set wns_p [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    if {$wns_p < 0.0} { phys_opt_design -directive AggressiveExplore }
    route_design -directive Explore
  } else {
    puts ">>> [clock format [clock seconds]] Running incremental route_design..."
    route_design
  }
  set wns_chk [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
  if {$wns_chk < 0.0} {
    puts [format ">>> Post-route WNS=%.3f ns < 0, running phys_opt_design + tns_cleanup..." $wns_chk]
    phys_opt_design -directive Explore
    route_design -tns_cleanup
    set wns_chk2 [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    if {$wns_chk2 < 0.0} {
      phys_opt_design -directive AggressiveExplore
      route_design -tns_cleanup
    }
  }
  set whs_chk [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
  if {$whs_chk < 0.0} {
    puts [format ">>> Post-route WHS=%.3f ns < 0, running hold_fix..." $whs_chk]
    phys_opt_design -hold_fix
    route_design -tns_cleanup
  }
  write_checkpoint -force "${outdir}/post_route.dcp"
} else {
  set place_dir [expr {[info exists ::env(PLACE_DIR)] && $::env(PLACE_DIR) ne "" ? $::env(PLACE_DIR) : "AltSpreadLogic_high"}]
  puts ">>> [clock format [clock seconds]] Running place_design (${place_dir})..."
  place_design -directive $place_dir
  write_checkpoint -force "${outdir}/post_place.dcp"

  set wns_p [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
  puts [format ">>> [clock format [clock seconds]] Post-place WNS=%+.3f ns" $wns_p]
  if {$wns_p < 0.0} {
    puts ">>> [clock format [clock seconds]] Running post-place phys_opt_design (AggressiveExplore)..."
    phys_opt_design -directive AggressiveExplore
  }

  puts ">>> [clock format [clock seconds]] Running route_design (Explore)..."
  route_design -directive Explore
  write_checkpoint -force "${outdir}/post_route.dcp"

  source closing_lib.tcl
  close_timing 6
  write_checkpoint -force "${outdir}/post_route.dcp"
  report_paths "${outdir}/route_paths.rpt"
}

report_utilization -file "${outdir}/route_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/route_hier.rpt"
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 20 -file "${outdir}/route_timing.rpt"
report_clock_interaction -file "${outdir}/clock_interaction.rpt"
report_bus_skew -file "${outdir}/bus_skew.rpt"
source ptr_bits.tcl; ptr_bits "${outdir}/ptr_bits.rpt"
check_timing -verbose -file "${outdir}/check_timing.rpt"

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts [format ">>> [clock format [clock seconds]] FINAL POST-ROUTE TIMING: WNS=%+.3f ns  WHS=%+.3f ns  WPWS=%+.3f ns" $wns $whs [source closing_lib.tcl; wpws_now]]

# Log TRUE cross-clock routed datapath delays on DDR4 async CDC crossings (governed by set_max_delay -datapath_only!)
set _c_ui  [get_clocks -of_objects [get_pins u_ddr4_0/c0_ddr4_ui_clk]]
set _c_soc [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]]
foreach {label fc tc} [list \
  "DDR4 soc->ui" $_c_soc $_c_ui \
  "DDR4 ui->soc" $_c_ui  $_c_soc \
] {
  set p [get_timing_paths -from $fc -to $tc -delay_type max -max_paths 1 -quiet]
  if {[llength $p] > 0} {
    puts [format ">>> CDC CROSS-CLOCK (%s): max_datap=%.3f ns  slack=%+.3f ns" $label [get_property DATAPATH_DELAY $p] [get_property SLACK $p]]
  }
}

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force "${outdir}/ku5p_x86_pc_soc.bit"
source soc_clock.tcl; design_sheet "${outdir}/design.txt" [list "${outdir}/ku5p_x86_pc_soc.bit" "${outdir}/route_timing.rpt" "${outdir}/route_util.rpt" "${outdir}/bus_skew.rpt" "${outdir}/ptr_bits.rpt" "${outdir}/check_timing.rpt"]
puts ">>> [clock format [clock seconds]] BITSTREAM READY: ${outdir}/ku5p_x86_pc_soc.bit"
