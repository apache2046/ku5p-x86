# ==============================================================================
# sd_card.xdc — microSD slot J12 (base board schematic sheet 11; connectors: base sheet 2, core board sheet 12): bank 84, 3.3 V, 4.7k pull-ups on CMD and DAT0..3 on
# the board. Used by the PC (it can only read) and by the card tool. Read behind the clocks of the design. Both have soc/net/sd_phy.sv: sd_clock is u_sd_clock.
#
# The card's clock is made in the 250 MHz clock (T = 4 ns): at 50 MHz up at 0, down at 2 T, up again at 5 T. 25 MHz and the slow beginning have the same edges further apart.
# ==============================================================================
set_property -dict {PACKAGE_PIN AE13 IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW} [get_ports sd_clk]
set_property -dict {PACKAGE_PIN AF13 IOSTANDARD LVCMOS33 DRIVE 8 SLEW SLOW} [get_ports sd_cmd]
set_property -dict {PACKAGE_PIN AF15 IOSTANDARD LVCMOS33} [get_ports {sd_dat[0]}]
set_property -dict {PACKAGE_PIN AF14 IOSTANDARD LVCMOS33} [get_ports {sd_dat[1]}]
set_property -dict {PACKAGE_PIN AD14 IOSTANDARD LVCMOS33} [get_ports {sd_dat[2]}]
set_property -dict {PACKAGE_PIN AD13 IOSTANDARD LVCMOS33} [get_ports {sd_dat[3]}]
# the switch of the slot: closed with a card, 10k to 1.2 V (bank 66, next to the reset key; in a byte group that the DDR4 controller calibrates)
set_property -dict {PACKAGE_PIN L22 IOSTANDARD LVCMOS12} [get_ports sd_cd_n]
set_false_path -from [get_ports sd_cd_n]

create_generated_clock -name sd_clk -source [get_pins -hier -filter {NAME =~ *u_sd_clock/sd_clk_reg/C}] -edges {1 5 11} [get_ports sd_clk]

# to the card: changes at 2 T, taken by the card at 5 T: setup 6 ns, hold 2 ns, 0.5 ns for the board
set_output_delay -clock sd_clk -max  6.5 [get_ports sd_cmd]
set_output_delay -clock sd_clk -min -2.5 [get_ports sd_cmd]
set_multicycle_path -setup -start 3 -to [get_clocks sd_clk]
set_multicycle_path -hold  -start 4 -to [get_clocks sd_clk]
# from the card: 2.5 .. 14 ns after its clock, 1 ns for the board both ways; taken at 6 T: that is enough for the slowest card (the
# designs begin with 5 T, which fits the card measured on the board better, and go on to 6 and 7 T after errors; the registers in the pads are the same)
set_input_delay -clock sd_clk -max 15.0 [get_ports {sd_cmd sd_dat[*]}]
set_input_delay -clock sd_clk -min  2.5 [get_ports {sd_cmd sd_dat[*]}]
set_multicycle_path -setup -end 6 -from [get_clocks sd_clk]
set_multicycle_path -hold  -end 4 -from [get_clocks sd_clk]
# the way of this design's own command through the pad back into the input register is not used
set_false_path -from [get_cells -hier -filter {NAME =~ *u_sd_command/cmd_o_reg* || NAME =~ *u_sd_command/cmd_t_reg*}] -to [get_cells -hier -filter {NAME =~ *u_sd_clock/in_cmd_reg*}]
