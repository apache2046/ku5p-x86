"""mkprobe.py <variant>...: builds hdmi_probe with one of the output standards of the TMDS pins, in .build/hdmi_probe_<variant> (Vivado 2025.2 in the VM vivado2025); all named variants at the same time.
  lvds    LVDS, needs VCCO 1.8 V (what the design used so far): a current of about 3.5 mA into 50 ohm at the sink parallel to the 49.9 ohm to 3.3 V on the board (R18-R25) = about 175 mV per line
  sstl18  DIFF_SSTL18_I, 60 ohm drivers, VCCO 1.8 V: 1.8 * 25 / (60 + 25) = 0.53 V per line (TMDS: 0.4 to 0.6 V)
  sstl12  DIFF_SSTL12, 40 ohm drivers, VCCO 1.2 V: 1.2 * 25 / (40 + 25) = 0.46 V per line"""
import os, subprocess, sys
W = os.path.abspath(os.path.join(os.path.dirname(__file__), '../../..')); P = os.path.dirname(W)
STD = {'lvds': ('LVDS', ''), 'sstl18': ('DIFF_SSTL18_I', 'OUTPUT_IMPEDANCE RDRV_60_60 SLEW FAST'), 'sstl12': ('DIFF_SSTL12', 'OUTPUT_IMPEDANCE RDRV_40_40 SLEW FAST')}
J = []
for v in sys.argv[1:]:                                          # <variant>[@bank whose supply is measured]
    io, more = STD[v.split('@')[0]]; bank = v.split('@')[1] if '@' in v else '65'; D = f'{W}/.build/hdmi_probe_{v}'; os.makedirs(D, exist_ok=True); R = '/work/' + os.path.basename(W)
    pins = '\n'.join(f'set_property -dict {{PACKAGE_PIN {p} IOSTANDARD {io} {more}}} [get_ports {{{n}}}]' for p, n in (('R20', 'tmds_data_p[2]'), ('N23', 'tmds_data_p[1]'), ('R22', 'tmds_data_p[0]'), ('P20', 'tmds_clk_p')))
    open(D + '/pins.xdc', 'w').write(f'''create_clock -period 10.000 [get_ports sys_clk_p]
set_property PACKAGE_PIN J23 [get_ports sys_clk_p]
set_property IOSTANDARD DIFF_HSTL_I_12 [get_ports sys_clk_p]
set_property -dict {{PACKAGE_PIN F15 IOSTANDARD LVCMOS12}} [get_ports uart_txd]
set_property -dict {{PACKAGE_PIN AE18 IOSTANDARD LVCMOS12}} [get_ports fan_pwm]
{pins}
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property CFGBVS GND [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
''')
    open(D + '/run.tcl', 'w').write(f'''set_param general.maxThreads 3
read_verilog -sv {R}/tools/hdmicap/probe/hdmi_probe.sv {R}/soc/vendor/hdmi/hdmi_tx_pads.sv
read_verilog {R}/soc/vendor/hdmi/dvi_encoder.v {R}/soc/vendor/hdmi/serializer_10_to_1.v {R}/soc/vendor/hdmi/asyn_rst_syn.v
read_xdc pins.xdc
synth_design -top hdmi_probe -generic BANK={bank} -part xcku5p-ffvb676-2-i
opt_design; place_design; route_design
puts ">>> WNS [get_property SLACK [get_timing_paths -max_paths 1]]"
report_io -file io.rpt; report_drc -file drc.rpt
write_bitstream -force probe.bit
puts ">>> DONE"
''')
    J.append((v, D, subprocess.Popen(['bash', P + '/vivado2025_docker/run_vivado_2025.sh', 'batch', f'{os.path.basename(W)}/.build/hdmi_probe_{v}/run.tcl'], stdout=open(D + '/log.txt', 'w'), stderr=subprocess.STDOUT)))
    if len(J) == 1: import time; time.sleep(60 if 'Running' not in subprocess.run(['colima', 'list'], capture_output=True, text=True).stdout.split('vivado2025')[-1][:20] else 2)
for v, D, p in J: p.wait(); t = open(D + '/log.txt', errors='replace').read(); print(v, 'ok' if '>>> DONE' in t else 'FAILED', *[l for l in t.split('\n') if l.startswith(('>>>', 'ERROR', 'CRITICAL'))][:8], sep='\n   ')
