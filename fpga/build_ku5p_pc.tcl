# ==============================================================================
# build_ku5p_pc.tcl — Vivado 2025.2 Full Standalone ku5p-x86 PC SoC Bitstream
# Target: ALIENTEK ATK-KU5 (xcku5p-ffvb676-2-i)
#   - ku5p-x86 Superscalar OoO x86-32 + ext80 x87 + PIPT MMU + 1 MiB URAM L2
#   - S3 Trio64V+ PCI GPU (1 MiB URAM VRAM) + 1280x720p60 HDMI Video & 48kHz Audio
#   - Sound Blaster 16 + OPL3 FM + IBM PC/AT Chipset + Primary ATA/IDE
#   - Pure-RTL Gigabit Ethernet RGMII UDP Disk (4K cache) + HID + Console
#   - Physical J16 PS/2 Open-Drain Dual-Mux + 2 GB DDR4 MIG (128 MiB guest RAM)
#
# Run from /Volumes/ext_data/github/XCKU5P via:
#   ./vivado2025_docker/run_vivado_2025.sh batch ku5p-x86/fpga/build_ku5p_pc.tcl
# ==============================================================================
set part "xcku5p-ffvb676-2-i"
set repo ".."
set outdir [expr {[info exists ::env(OUT_DIR)] && $::env(OUT_DIR) ne "" ? $::env(OUT_DIR) : "out_pc_soc"}]
file mkdir $outdir

# Optional clock-divider override via env (default 9.0 -> 122.917 MHz 0-violation sign-off; 8.0 -> 138.28 MHz)
set soc_div  [expr {[info exists ::env(SOC_CLK_DIV_F)] ? $::env(SOC_CLK_DIV_F) : "9.0"}]
set soc_rate [expr {[info exists ::env(SOC_CLK_RATE)]  ? $::env(SOC_CLK_RATE)  : "122916667"}]

set_param general.maxThreads 2
set_param synth.maxThreads 2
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

# Gigabit Ethernet RGMII PHY + Pure-RTL UDP Disk/HID Client + DDR4 Bridge + ATK-KU5 Top
read_verilog -sv "${repo}/soc/net/rgmii_phy_ku5p.sv"
read_verilog -sv "${repo}/soc/net/udp_disk_hid_client.sv"
read_verilog -sv "${repo}/soc/ku5p_ddr4_bridge.sv"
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

# Synthesize with -no_timing_driven (avoids Vivado 2025.2 pre-place single-thread hill-climbing blowup!)
puts ">>> [clock format [clock seconds]] Starting synth_design (ku5p_pc_top, -no_timing_driven)..."
synth_design -top ku5p_pc_top -part $part -flatten_hierarchy rebuilt -directive Default -no_timing_driven \
  -generic SOC_CLK_DIV_F=$soc_div \
  -generic SOC_CLK_RATE=$soc_rate

report_utilization -file "${outdir}/synth_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/synth_hier.rpt"
report_timing_summary -delay_type max -max_paths 20 -file "${outdir}/synth_timing.rpt"
write_checkpoint -force "${outdir}/post_synth.dcp"

set_param general.maxThreads 4
puts ">>> [clock format [clock seconds]] Running opt_design (ExploreWithRemap)..."
opt_design -directive ExploreWithRemap
write_checkpoint -force "${outdir}/post_opt.dcp"

puts ">>> [clock format [clock seconds]] Running place_design (AltSpreadLogic_medium)..."
place_design -directive AltSpreadLogic_medium
write_checkpoint -force "${outdir}/post_place.dcp"

puts ">>> [clock format [clock seconds]] Running post-place phys_opt_design (AggressiveExplore)..."
phys_opt_design -directive AggressiveExplore

puts ">>> [clock format [clock seconds]] Running route_design (Explore)..."
route_design -directive Explore
write_checkpoint -force "${outdir}/post_route.dcp"

puts ">>> [clock format [clock seconds]] Running post-route phys_opt_design (Explore)..."
phys_opt_design -directive Explore

report_utilization -file "${outdir}/route_util.rpt"
report_utilization -hierarchical -hierarchical_depth 3 -file "${outdir}/route_hier.rpt"
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 20 -file "${outdir}/route_timing.rpt"
report_clock_interaction -file "${outdir}/clock_interaction.rpt"

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts [format ">>> [clock format [clock seconds]] FINAL POST-ROUTE TIMING: WNS=%+.3f ns  WHS=%+.3f ns" $wns $whs]

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
write_bitstream -force "${outdir}/ku5p_x86_pc_soc.bit"
puts ">>> [clock format [clock seconds]] BITSTREAM READY: ${outdir}/ku5p_x86_pc_soc.bit"
