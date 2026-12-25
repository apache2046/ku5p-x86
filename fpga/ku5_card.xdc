# ku5_card.xdc — the card tool (soc/cardtool/ku5_card_top.sv): board clock, reset, LEDs, fan, network as in atk_ku5_pc.xdc; the slot: sd_card.xdc
create_clock -period 10.000 -name sys_clk_p [get_ports sys_clk_p]
set_property PACKAGE_PIN J23 [get_ports sys_clk_p]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports sys_clk_p]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports sys_clk_n]
set_property -dict {PACKAGE_PIN L23  IOSTANDARD LVCMOS12} [get_ports sys_rst_n]
set_property -dict {PACKAGE_PIN G26  IOSTANDARD LVCMOS12} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN G25  IOSTANDARD LVCMOS12} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN F15  IOSTANDARD LVCMOS12} [get_ports uart_txd]
set_property -dict {PACKAGE_PIN AE18 IOSTANDARD LVCMOS12} [get_ports fan_pwm]
set_false_path -from [get_ports sys_rst_n]
set_false_path -to [get_ports {led[*] uart_txd fan_pwm eth_rst_n eth_mdc eth_mdio}]

create_clock -period 8.000 -name eth_rxc [get_ports eth_rxc]
set_property -dict {PACKAGE_PIN G12 IOSTANDARD LVCMOS33} [get_ports eth_rxc]
set_property -dict {PACKAGE_PIN F12 IOSTANDARD LVCMOS33} [get_ports eth_rx_ctl]
set_property -dict {PACKAGE_PIN F14 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[0]}]
set_property -dict {PACKAGE_PIN F13 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[1]}]
set_property -dict {PACKAGE_PIN H14 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[2]}]
set_property -dict {PACKAGE_PIN G14 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[3]}]
set_property -dict {PACKAGE_PIN H12 IOSTANDARD LVCMOS33} [get_ports eth_txc]
set_property -dict {PACKAGE_PIN J12 IOSTANDARD LVCMOS33} [get_ports eth_tx_ctl]
set_property -dict {PACKAGE_PIN H13 IOSTANDARD LVCMOS33} [get_ports {eth_txd[0]}]
set_property -dict {PACKAGE_PIN J13 IOSTANDARD LVCMOS33} [get_ports {eth_txd[1]}]
set_property -dict {PACKAGE_PIN J14 IOSTANDARD LVCMOS33} [get_ports {eth_txd[2]}]
set_property -dict {PACKAGE_PIN J15 IOSTANDARD LVCMOS33} [get_ports {eth_txd[3]}]
set_property -dict {PACKAGE_PIN D14 IOSTANDARD LVCMOS33} [get_ports eth_rst_n]
set_property -dict {PACKAGE_PIN E12 IOSTANDARD LVCMOS33} [get_ports eth_mdc]
set_property -dict {PACKAGE_PIN E13 IOSTANDARD LVCMOS33} [get_ports eth_mdio]
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -hier -filter {NAME =~ *eth_rxc*IBUF*}]
# (the clock of the network where the PC has it: the same delays at its pins, no CRC errors there)
set_property LOC BUFGCE_HDIO_X1Y5 [get_cells u_rgmii_phy/u_bufg_eth_rxc]
set_property USER_CLOCK_ROOT X1Y2 [get_nets -of_objects [get_pins u_rgmii_phy/u_bufg_eth_rxc/O]]

# the lines of the slot this design drives, too
set_property -dict {DRIVE 8 SLEW SLOW} [get_ports {sd_dat[*]}]
set_output_delay -clock sd_clk -max  6.5 [get_ports {sd_dat[*]}]
set_output_delay -clock sd_clk -min -2.5 [get_ports {sd_dat[*]}]

# between the clocks: levels, and registers that stand still while they are read (the memories have two clocks of their own)
set_max_delay -datapath_only -from [get_clocks eth_rxc] -to [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]] 6.000
set_max_delay -datapath_only -from [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]] -to [get_clocks eth_rxc] 6.000
# (only the 50 MHz clock is cut off, everything between it and the others goes through synchronizers. sd_clk and the 250 MHz clock stay together: the lines of the slot are timed between them)
set_false_path -from [get_clocks -of_objects [get_pins u_mmcm/CLKOUT1]] -to [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]]
set_false_path -from [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]] -to [get_clocks -of_objects [get_pins u_mmcm/CLKOUT1]]
set_false_path -from [get_clocks -of_objects [get_pins u_mmcm/CLKOUT1]] -to [get_clocks eth_rxc]
set_false_path -from [get_clocks eth_rxc] -to [get_clocks -of_objects [get_pins u_mmcm/CLKOUT1]]
# the way of this design's own data through the pad back into the input register is not used
set_false_path -from [get_cells -hier -filter {NAME =~ *u_sd_remote/sd_dat_o_reg* || NAME =~ *u_sd_remote/sd_dat_t_reg*}] -to [get_cells -hier -filter {NAME =~ *u_sd_clock/in_dat_reg*}]

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property CFGBVS GND [current_design]
