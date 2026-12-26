# ==============================================================================
# build_ku5_card.tcl — bitstream of the card tool (soc/cardtool, tools/ku5_card.py): reads and writes the microSD card in slot J12. No DDR4 controller, no PC: minutes.
#   TCL=build_ku5_card.tcl fpga/snap_build.sh card1        -> .build/card1/fpga/out_card/ku5_card.bit   (load it over JTAG only, not into the flash)
# ==============================================================================
set repo ".."
set outdir "out_card"
file mkdir $outdir
set_param general.maxThreads 8
set_part "xcku5p-ffvb676-2-i"
foreach f {soc/net/rgmii_phy_ku5p.sv soc/net/sd_phy.sv soc/cardtool/sd_remote.sv soc/cardtool/card_net.sv soc/cardtool/card_core.sv soc/cardtool/ku5_card_top.sv} { read_verilog -sv "${repo}/$f" }
read_xdc "${repo}/fpga/sd_card.xdc"
read_xdc "${repo}/fpga/ku5_card.xdc"
synth_design -top ku5_card_top -part "xcku5p-ffvb676-2-i" -flatten_hierarchy rebuilt
opt_design
place_design
phys_opt_design
route_design
report_utilization    -file "${outdir}/util.rpt"
report_timing_summary -delay_type min_max -report_unconstrained -max_paths 10 -file "${outdir}/timing.rpt"
report_clock_interaction -file "${outdir}/clock_interaction.rpt"
# the slot: delays of every line and what is left of the time (the numbers the sampling time in sd_phy.sv rests on)
set f [open "${outdir}/sd_pins.txt" w]
foreach p [concat [get_ports sd_cmd] [lsort [get_ports {sd_dat[*]}]]] {
  foreach {what paths} [list "in  setup" [get_timing_paths -from $p -delay_type max -max_paths 1] "in  hold " [get_timing_paths -from $p -delay_type min -max_paths 1] "out setup" [get_timing_paths -to $p -delay_type max -max_paths 1] "out hold " [get_timing_paths -to $p -delay_type min -max_paths 1]] {
    foreach t $paths { puts $f [format "%-10s %s  slack %+.3f ns  data path %.3f ns" $p $what [get_property SLACK $t] [get_property DATAPATH_DELAY $t]] }
  }
}
foreach r [get_cells -hier -filter {NAME =~ *u_sd_clock/sd_clk_reg || NAME =~ *u_sd_clock/in_*_reg* || NAME =~ *u_sd_command/cmd_*_reg || NAME =~ *sd_dat_*_reg*}] { puts $f [format "%-50s %s" $r [get_property LOC $r]] }
close $f
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
source closing_lib.tcl
puts [format ">>> card tool: WNS %+.3f ns, WHS %+.3f ns, WPWS %+.3f ns; the lines of the slot: %s/sd_pins.txt" $wns $whs [wpws_now] $outdir]
write_checkpoint -force "${outdir}/post_route.dcp"
if {$wns < 0.0 || $whs < 0.0} { puts "ERROR: timing is not met, no bitstream"; exit 3 }
write_bitstream -force "${outdir}/ku5_card.bit"
