# ==============================================================================
# regen_ddr4_2025.tcl — Regenerate ATK-KU5 ddr4_0 MIG IP cleanly in Vivado 2025.2
# Produces fpga/ip/ddr4_0/ddr4_0.dcp + ddr4_0.xdc for non-project full-SoC builds
# ==============================================================================
set_param general.maxThreads 4
set part "xcku5p-ffvb676-2-i"

create_project -in_memory -part $part
set xci_path "ip/ddr4_0/ddr4_0.xci"
puts ">>> [clock format [clock seconds]] Reading & upgrading $xci_path for Vivado 2025.2..."
read_ip $xci_path
upgrade_ip [get_ips ddr4_0]
generate_target all [get_ips ddr4_0]
synth_ip [get_ips ddr4_0]
puts ">>> [clock format [clock seconds]] ddr4_0 Vivado 2025.2 OOC synthesis complete!"
