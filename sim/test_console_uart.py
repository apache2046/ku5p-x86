#!/usr/bin/env python3
"""The serial line of COM1 and port E9h (console_uart in soc/ku5p_pc_top.sv) with the clocks that fpga/soc_clock.tcl may choose after routing: nothing is lost when the program waits for room, the baud rate is
right, "busy" ends with the last stop bit (sim/tb_console_uart.cpp). And: every number that depends on the clock (soc/konst.sv) is changed by soc_clock.tcl. (That COM1 shows full and busy: sim/test_pc_chipset_std.py)"""
import glob, os, re, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); bad = 0
here = {m for f in glob.glob(R + '/soc/**/*.sv', recursive=True) for m in re.findall(r'\bkonst\s*#\(.*?\)\s+(u_k_\w+)\s*\(', open(f, errors='replace').read())}; tcl = set(re.findall(r'\bu_k_\w+', open(R + '/fpga/soc_clock.tcl').read()))
if here != tcl or len(here) < 6: bad += 1; print('numbers of the clock in the sources and in soc_clock.tcl:', sorted(here), sorted(tcl))
r = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', 'fast', '-CFLAGS', '-O2', '-Wno-fatal', '-Wno-lint', '--no-timing', '--timescale-override', '1ns/1ps', '--top-module', 'console_uart', '-Mdir', 'sim/obj_console_uart', '-o', 'tb', 'soc/ku5p_pc_top.sv', 'sim/tb_console_uart.cpp'], cwd=R, capture_output=True, text=True)
if r.returncode: sys.exit((r.stdout + r.stderr)[-2500:])
for div in (8.75, 9.0, 9.125, 9.375, 9.5):
    hz = int(1500e6 / div + 0.5); r = subprocess.run([R + '/sim/obj_console_uart/tb', str(1500e6 / div), str((hz + 57600) // 115200)], capture_output=True, text=True); print(r.stdout.strip()[-600:]); bad += r.returncode != 0
print('FAIL' if bad else 'PASS'); sys.exit(bad != 0)
