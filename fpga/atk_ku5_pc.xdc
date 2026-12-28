# ==============================================================================
# ALIENTEK ATK-KU5 (XCKU5P-FFVB676-2-I) Standalone ku5p-x86 PC SoC Constraints
# Pinouts verified against official ATK-KU5 demos & board-tested reference builds:
#   - 100 MHz diff clock + 2 GB DDR4 + UART/LED/KEY/FAN + YT8531 GbE RGMII
#   - Bank 65 1.8V LVDS HDMI OUT (J7, jumper J5 = 1-2)
#   - Bank 87 LVCMOS33 J16 PS/2, open drain, for a real keyboard and mouse (J11/J10 KBD, J9/H9 MSE)
# ==============================================================================

# ── 100 MHz Differential System Clock (-> ddr4_0 MIG) ──
create_clock -period 10.000 -name sys_clk_p [get_ports sys_clk_p]
set_property PACKAGE_PIN J23 [get_ports sys_clk_p]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports sys_clk_p]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports sys_clk_n]

# ── Reset, LEDs, CH340E UART, Quiet Fan PWM (Bank 66 LVCMOS12) & Keys (Bank 65 = 1.8V w/ J5=1-2 HDMI!) ──
set_property -dict {PACKAGE_PIN L23  IOSTANDARD LVCMOS12} [get_ports sys_rst_n]
set_property -dict {PACKAGE_PIN N22  IOSTANDARD LVCMOS18} [get_ports {key[0]}]
set_property -dict {PACKAGE_PIN N21  IOSTANDARD LVCMOS18} [get_ports {key[1]}]
set_property -dict {PACKAGE_PIN G26  IOSTANDARD LVCMOS12} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN G25  IOSTANDARD LVCMOS12} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN F15  IOSTANDARD LVCMOS12} [get_ports uart_txd]
set_property -dict {PACKAGE_PIN B16  IOSTANDARD LVCMOS12} [get_ports uart_rxd]
set_property -dict {PACKAGE_PIN AE18 IOSTANDARD LVCMOS12} [get_ports fan_pwm]

# ── HDMI OUT (J7, Bank 65 1.8V LVDS; jumper J5 MUST be 1-2 = 1.8V!) ──
set_property -dict {PACKAGE_PIN R20 IOSTANDARD LVDS} [get_ports {tmds_data_p[2]}]
set_property -dict {PACKAGE_PIN N23 IOSTANDARD LVDS} [get_ports {tmds_data_p[1]}]
set_property -dict {PACKAGE_PIN R22 IOSTANDARD LVDS} [get_ports {tmds_data_p[0]}]
set_property -dict {PACKAGE_PIN P20 IOSTANDARD LVDS} [get_ports tmds_clk_p]

# ── Physical J16 PS/2 Open-Drain Bus (Bank 87 LVCMOS33; the keyboard and mouse of the host program do not use it: their bytes enter ps2.v directly) ──
set_property -dict {PACKAGE_PIN J11 IOSTANDARD LVCMOS33 DRIVE 4 SLEW SLOW PULLTYPE PULLUP} [get_ports {ps2_bus[0]}]
set_property -dict {PACKAGE_PIN J10 IOSTANDARD LVCMOS33 DRIVE 4 SLEW SLOW PULLTYPE PULLUP} [get_ports {ps2_bus[1]}]
set_property -dict {PACKAGE_PIN J9  IOSTANDARD LVCMOS33 DRIVE 4 SLEW SLOW PULLTYPE PULLUP} [get_ports {ps2_bus[2]}]
set_property -dict {PACKAGE_PIN H9  IOSTANDARD LVCMOS33 DRIVE 4 SLEW SLOW PULLTYPE PULLUP} [get_ports {ps2_bus[3]}]

# ── Onboard Battery-Backed PCF8563 Hardware RTC I2C (Bank 84 LVCMOS33, ku5_pin.xdc) ──
set_property -dict {PACKAGE_PIN AC13 IOSTANDARD LVCMOS33 DRIVE 4 SLEW SLOW PULLTYPE PULLUP} [get_ports iic_scl]
set_property -dict {PACKAGE_PIN AC14 IOSTANDARD LVCMOS33 DRIVE 4 SLEW SLOW PULLTYPE PULLUP} [get_ports iic_sda]

# ── YT8531 Gigabit Ethernet RGMII (Bank 87 LVCMOS33) ──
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
# Pin eth_rxc BUFGCE_HDIO to X1Y5 (avoids DDR4 c0_riu_clk routing conflict on X1Y6/X1Y7)
# and clock root to X1Y2 so HDIO IDDRE1 clock delay stays center-aligned (0 CRC errors!)
set_property LOC BUFGCE_HDIO_X1Y5 [get_cells u_rgmii_phy/u_bufg_eth_rxc]
set_property USER_CLOCK_ROOT X1Y2 [get_nets -of_objects [get_pins u_rgmii_phy/u_bufg_eth_rxc/O]]

# ── 2 GB 32-bit DDR4 Pins (Bank 66 / Bank 67, ATK-KU5 18_top_ddr4_rw.xdc) ──
set_property PACKAGE_PIN D25 [get_ports c0_ddr4_act_n]
set_property PACKAGE_PIN H22 [get_ports {c0_ddr4_adr[0]}]
set_property PACKAGE_PIN C26 [get_ports {c0_ddr4_adr[1]}]
set_property PACKAGE_PIN F23 [get_ports {c0_ddr4_adr[2]}]
set_property PACKAGE_PIN F25 [get_ports {c0_ddr4_adr[3]}]
set_property PACKAGE_PIN E26 [get_ports {c0_ddr4_adr[4]}]
set_property PACKAGE_PIN J25 [get_ports {c0_ddr4_adr[5]}]
set_property PACKAGE_PIN D26 [get_ports {c0_ddr4_adr[6]}]
set_property PACKAGE_PIN K23 [get_ports {c0_ddr4_adr[7]}]
set_property PACKAGE_PIN B25 [get_ports {c0_ddr4_adr[8]}]
set_property PACKAGE_PIN G24 [get_ports {c0_ddr4_adr[9]}]
set_property PACKAGE_PIN E25 [get_ports {c0_ddr4_adr[10]}]
set_property PACKAGE_PIN B26 [get_ports {c0_ddr4_adr[11]}]
set_property PACKAGE_PIN H23 [get_ports {c0_ddr4_adr[12]}]
set_property PACKAGE_PIN L25 [get_ports {c0_ddr4_adr[13]}]
set_property PACKAGE_PIN K26 [get_ports {c0_ddr4_adr[14]}]
set_property PACKAGE_PIN M25 [get_ports {c0_ddr4_adr[15]}]
set_property PACKAGE_PIN M26 [get_ports {c0_ddr4_adr[16]}]
set_property PACKAGE_PIN H21 [get_ports {c0_ddr4_ba[0]}]
set_property PACKAGE_PIN L24 [get_ports {c0_ddr4_ba[1]}]
set_property PACKAGE_PIN F24 [get_ports {c0_ddr4_bg[0]}]
set_property PACKAGE_PIN H24 [get_ports {c0_ddr4_cke[0]}]
set_property PACKAGE_PIN H26 [get_ports {c0_ddr4_odt[0]}]
set_property PACKAGE_PIN D24 [get_ports {c0_ddr4_cs_n[0]}]
set_property PACKAGE_PIN D23 [get_ports {c0_ddr4_ck_t[0]}]
set_property PACKAGE_PIN J26 [get_ports c0_ddr4_reset_n]
set_property PACKAGE_PIN G15 [get_ports {c0_ddr4_dm_dbi_n[0]}]
set_property PACKAGE_PIN H18 [get_ports {c0_ddr4_dm_dbi_n[1]}]
set_property PACKAGE_PIN C18 [get_ports {c0_ddr4_dm_dbi_n[2]}]
set_property PACKAGE_PIN A22 [get_ports {c0_ddr4_dm_dbi_n[3]}]
set_property PACKAGE_PIN G17 [get_ports {c0_ddr4_dq[0]}]
set_property PACKAGE_PIN H17 [get_ports {c0_ddr4_dq[1]}]
set_property PACKAGE_PIN D15 [get_ports {c0_ddr4_dq[2]}]
set_property PACKAGE_PIN E15 [get_ports {c0_ddr4_dq[3]}]
set_property PACKAGE_PIN G16 [get_ports {c0_ddr4_dq[4]}]
set_property PACKAGE_PIN H16 [get_ports {c0_ddr4_dq[5]}]
set_property PACKAGE_PIN C16 [get_ports {c0_ddr4_dq[6]}]
set_property PACKAGE_PIN D16 [get_ports {c0_ddr4_dq[7]}]
set_property PACKAGE_PIN F19 [get_ports {c0_ddr4_dq[8]}]
set_property PACKAGE_PIN F18 [get_ports {c0_ddr4_dq[9]}]
set_property PACKAGE_PIN G21 [get_ports {c0_ddr4_dq[10]}]
set_property PACKAGE_PIN G20 [get_ports {c0_ddr4_dq[11]}]
set_property PACKAGE_PIN D18 [get_ports {c0_ddr4_dq[12]}]
set_property PACKAGE_PIN E18 [get_ports {c0_ddr4_dq[13]}]
set_property PACKAGE_PIN D20 [get_ports {c0_ddr4_dq[14]}]
set_property PACKAGE_PIN D19 [get_ports {c0_ddr4_dq[15]}]
set_property PACKAGE_PIN B20 [get_ports {c0_ddr4_dq[16]}]
set_property PACKAGE_PIN B19 [get_ports {c0_ddr4_dq[17]}]
set_property PACKAGE_PIN B17 [get_ports {c0_ddr4_dq[18]}]
set_property PACKAGE_PIN C17 [get_ports {c0_ddr4_dq[19]}]
set_property PACKAGE_PIN A15 [get_ports {c0_ddr4_dq[20]}]
set_property PACKAGE_PIN B15 [get_ports {c0_ddr4_dq[21]}]
set_property PACKAGE_PIN A20 [get_ports {c0_ddr4_dq[22]}]
set_property PACKAGE_PIN A19 [get_ports {c0_ddr4_dq[23]}]
set_property PACKAGE_PIN D21 [get_ports {c0_ddr4_dq[24]}]
set_property PACKAGE_PIN E21 [get_ports {c0_ddr4_dq[25]}]
set_property PACKAGE_PIN B24 [get_ports {c0_ddr4_dq[26]}]
set_property PACKAGE_PIN C23 [get_ports {c0_ddr4_dq[27]}]
set_property PACKAGE_PIN A25 [get_ports {c0_ddr4_dq[28]}]
set_property PACKAGE_PIN A24 [get_ports {c0_ddr4_dq[29]}]
set_property PACKAGE_PIN B22 [get_ports {c0_ddr4_dq[30]}]
set_property PACKAGE_PIN C22 [get_ports {c0_ddr4_dq[31]}]
set_property PACKAGE_PIN E16 [get_ports {c0_ddr4_dqs_t[0]}]
set_property PACKAGE_PIN F20 [get_ports {c0_ddr4_dqs_t[1]}]
set_property PACKAGE_PIN A17 [get_ports {c0_ddr4_dqs_t[2]}]
set_property PACKAGE_PIN C21 [get_ports {c0_ddr4_dqs_t[3]}]

# ── Asynchronous Clock Groups (DDR4 UI / 50M / SoC / OPL3 Audio / HDMI pix+5x+2.5x / RGMII / JTAG USER4) ──
# NOTE: u_hdmi_mmcm CLKOUT0 (74.22 MHz pix), CLKOUT1 (371.09 MHz 5x), and u_bufg_25x (185.55 MHz 2.5x)
# are synchronous inside OSERDESE3 (serializer_10_to_1) and MUST stay in the same clock group!
create_clock -period 100.000 -name jtag_bscan_tck [get_pins u_bscan4/TCK]
# Keep c_ui (250 MHz DDR4 UI) & c_soc in the SAME set_clock_groups bucket so both stay
# async to 50M/aud/HDMI/RGMII/JTAG while c_ui <-> c_soc is strictly governed by UG903
# set_max_delay -datapath_only + set_bus_skew (set_clock_groups would otherwise override them!).
set_clock_groups -asynchronous \
    -group [get_clocks -of_objects [get_pins {u_ddr4_0/c0_ddr4_ui_clk u_soc_mmcm/CLKOUT0}]] \
    -group [get_clocks -of_objects [get_pins u_ddr4_0/addn_ui_clkout1]] \
    -group [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT1]] \
    -group [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT2]] \
    -group [get_clocks -of_objects [get_pins {u_hdmi_mmcm/CLKOUT0 u_hdmi_mmcm/CLKOUT1 u_bufg_25x/O}]] \
    -group [get_clocks eth_rxc] \
    -group [get_clocks jtag_bscan_tck]

# ── Strict UG903 Async CDC Constraints for u_ddr4_bridge (250 MHz ui_clk <-> SoC clk); the 3 FIFOs of u_vid_mem between the same clocks: 3. ──
# 1. Blanket -datapath_only cap (<= 6.0 ns < 2x ui_clk 8.0 ns window; auto-exempts async hold!)
set_max_delay -datapath_only \
    -from [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]] \
    -to   [get_clocks -of_objects [get_pins u_ddr4_0/c0_ddr4_ui_clk]] 6.000
set_max_delay -datapath_only \
    -from [get_clocks -of_objects [get_pins u_ddr4_0/c0_ddr4_ui_clk]] \
    -to   [get_clocks -of_objects [get_pins u_soc_mmcm/CLKOUT0]] 6.000
# 2. Tight <= 2.5 ns datapath + <= 2.0 ns bus-skew on all 6 Gray-coded pointer crossings!
#    (The synthesis may join the top bit of a Gray code with that of the binary pointer: the names on the sender's side fit both, or that bit would be without a limit, as in vd15)
set_max_delay -datapath_only \
    -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/*ptr*_soc_reg*}] \
    -to   [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/*_s1_ui_reg*}] 2.500
set_max_delay -datapath_only \
    -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/*ptr*_ui_reg*}] \
    -to   [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/*_s1_soc_reg*}] 2.500
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/wf_wptr*_soc_reg*}]     -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/wf_wptr_g_s1_ui_reg*}]     2.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/wf_rptr*_ui_reg*}]      -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/wf_rptr_g_s1_soc_reg*}]    2.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_req_wptr*_soc_reg*}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_req_wptr_g_s1_ui_reg*}] 2.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_req_rptr*_ui_reg*}]  -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_req_rptr_g_s1_soc_reg*}] 2.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_resp_wptr*_ui_reg*}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_resp_wptr_g_s1_soc_reg*}] 2.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_resp_rptr*_soc_reg*}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_ddr4_bridge/rf_resp_rptr_g_s1_ui_reg*}] 2.000
# 3. The FIFOs of u_vid_mem (writes, reads, data that comes back). The cap of 6 ns is enough for their data (the reader takes it two of its clocks after the pointer at the earliest:
#    8 ns) but not for the pointers in Gray code: all their bits within one clock of the sender, 6 ns (PC) or 4 ns (memory). Their top bit is that of the binary pointer (one register, wp or rp)
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_vid_mem/u_wq/wg_reg* || NAME =~ u_vid_mem/u_wq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_vid_mem/u_wq/wg1_reg*}] 5.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_vid_mem/u_wq/rg_reg* || NAME =~ u_vid_mem/u_wq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_vid_mem/u_wq/rg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_vid_mem/u_rq/wg_reg* || NAME =~ u_vid_mem/u_rq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_vid_mem/u_rq/wg1_reg*}] 5.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_vid_mem/u_rq/rg_reg* || NAME =~ u_vid_mem/u_rq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_vid_mem/u_rq/rg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_vid_mem/u_ds/wg_reg* || NAME =~ u_vid_mem/u_ds/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_vid_mem/u_ds/wg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_vid_mem/u_ds/rg_reg* || NAME =~ u_vid_mem/u_ds/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_vid_mem/u_ds/rg1_reg*}] 5.000

# ── The link to the host (u_link): FIFO pointers between the network clock (8 ns) and the memory clock (4 ns) or the PC's clock, in Gray code: all bits within one clock of the sender ──
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_link/u_net/u_rq/wg_reg* || NAME =~ u_link/u_net/u_rq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_link/u_net/u_rq/wg1_reg*}] 7.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_link/u_net/u_rq/rg_reg* || NAME =~ u_link/u_net/u_rq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_link/u_net/u_rq/rg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_link/u_net/u_tq/wg_reg* || NAME =~ u_link/u_net/u_tq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_link/u_net/u_tq/wg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_link/u_net/u_tq/rg_reg* || NAME =~ u_link/u_net/u_tq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_link/u_net/u_tq/rg1_reg*}] 7.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_link/u_con/wg_reg* || NAME =~ u_link/u_con/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_link/u_con/wg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_link/u_con/rg_reg* || NAME =~ u_link/u_con/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_link/u_con/rg1_reg*}] 7.000

# ── The Voodoo card (u_voodoo): the pointers of its five queues, in Gray code: all bits within one clock of the sender (125 MHz: 7 ns, 164 MHz: 5 ns, 250 MHz: 3 ns); the top bit is that of the binary pointer, see 3. above ──
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_hq/wg_reg* || NAME =~ u_voodoo/u_hq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_hq/wg1_reg*}] 5.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_hq/rg_reg* || NAME =~ u_voodoo/u_hq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_hq/rg1_reg*}] 7.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_ans/wg_reg* || NAME =~ u_voodoo/u_ans/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_ans/wg1_reg*}] 7.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_ans/rg_reg* || NAME =~ u_voodoo/u_ans/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_ans/rg1_reg*}] 5.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_vq/wg_reg* || NAME =~ u_voodoo/u_vq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_vq/wg1_reg*}] 7.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_vq/rg_reg* || NAME =~ u_voodoo/u_vq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_vq/rg1_reg*}] 5.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_mem/u_cq/wg_reg* || NAME =~ u_voodoo/u_mem/u_cq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_mem/u_cq/wg1_reg*}] 7.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_mem/u_cq/rg_reg* || NAME =~ u_voodoo/u_mem/u_cq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_mem/u_cq/rg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_mem/u_aq/wg_reg* || NAME =~ u_voodoo/u_mem/u_aq/wp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_mem/u_aq/wg1_reg*}] 3.000
set_bus_skew -from [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_voodoo/u_mem/u_aq/rg_reg* || NAME =~ u_voodoo/u_mem/u_aq/rp_reg*)}] -to [get_cells -quiet -hier -filter {IS_SEQUENTIAL && NAME =~ u_voodoo/u_mem/u_aq/rg1_reg*}] 7.000

# ── microSD slot J12: pins and times are in sd_card.xdc ──
# (the switch of the slot shares a byte group with the DDR4 controller, as the reset key does; nothing depends on it during calibration)
set_property UNAVAILABLE_DURING_CALIBRATION TRUE [get_ports sd_cd_n]

# ── Place HDMI MMCM & 5x/2.5x BUFGCE_DIV right inside Bank 65 (Clock Region X0Y1) ──
# Eliminates inter-region clock skew on OSERDESE3 CLK (5x) vs CLKDIV (2.5x) (UG949).
set_property LOC MMCM_X0Y1       [get_cells u_hdmi_mmcm]
set_property LOC BUFGCE_DIV_X0Y4 [get_cells u_bufg_5x]
set_property LOC BUFGCE_DIV_X0Y5 [get_cells u_bufg_25x]
set_property CLOCK_DELAY_GROUP hdmi_ser_grp [get_nets -of_objects [get_pins {u_bufg_5x/O u_bufg_25x/O}]]
set_property USER_CLOCK_ROOT X0Y1           [get_nets -of_objects [get_pins {u_bufg_5x/O u_bufg_25x/O}]]

# ── Center clk_soc root in X1Y2 (true KU5P X0..X2 centroid; minimizes BRAM->CLB clock skew!) ──
set_property USER_CLOCK_ROOT X1Y2 [get_nets -of_objects [get_pins u_bufg_soc/O]]

# ── Allow DDR4 50 MHz addn_ui_clkout1 to drive both u_hdmi_mmcm & u_soc_mmcm via dedicated clock backbone ──
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets -hier -filter {NAME =~ *u_ddr4_infrastructure/addn_ui_clkout1*}]

# ── Configuration & Bitstream Compression ──
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property CFGBVS GND [current_design]
