#!/usr/bin/env python3
"""The numbers of the SoC clock (soc/konst.sv) and the serial line of COM1 and port E9h, with every clock that may be chosen after routing.
fpga/soc_clock.tcl itself runs here, in tclsh; the commands of Vivado are replaced by a small model of the finished design: the flip-flops of every konst in the sources, with their widths, and the MMCM. What
the script leaves in these flip-flops is compared with what soc/konst.sv says about the numbers, and the clocks for a bit go into the simulation of console_uart (soc/ku5p_pc_top.sv, sim/tb_console_uart.cpp):
nothing is lost when the program waits for room, the baud rate is right for a receiver with its own clock, "busy" ends with the last stop bit. (That COM1 shows full and busy: sim/test_pc_chipset_std.py)"""
import glob, os, re, shutil, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); VCO = 1500e6; DIV = [x / 8 for x in range(70, 77)]; bad = 0
MODEL = r'''
proc get_cells {args} {
  global W
  set i [lsearch $args -filter]
  if {$i >= 0} { if {![regexp {NAME == (\S+)} [lindex $args [expr {$i + 1}]] - n]} { error "a filter that the model does not know: $args" }; return [lsearch -all -inline -regexp [array names W] "(^|/)$n\$"] }
  set p [lindex $args end]; if {$p eq "u_soc_mmcm"} { return $p }
  return [lsearch -all -inline -glob [array names ::INIT] [string map {[ \\[ ] \\]} $p]]
}
proc set_property {p v cells} { foreach c $cells { if {$p eq "INIT" && [info exists ::INIT($c)]} { set ::INIT($c) $v } elseif {$p eq "CLKOUT0_DIVIDE_F" && $c eq "u_soc_mmcm"} { set ::DIV $v } else { error "set_property $p $v $c" } } }
proc get_property {p c} { switch $p { INIT { return $::INIT($c) } CLKOUT0_DIVIDE_F { return $::DIV } PERIOD { return [expr {$::DIV / 1.5}] } SLACK { return [expr {$::DIV / 1.5 - $::LONGEST}] } default { error "get_property $p" } } }
proc get_clocks {args} { return clk_soc }
proc get_pins {args} { return pin }
proc get_timing_paths {args} { return path }
proc fresh {} { global W; foreach u [array names W] { for {set i 0} {$i < $W($u)} {incr i} { set ::INIT($u/r_reg\[$i\]) "1'bx" } } }
proc show {what} { global W; foreach u [array names W] { set b {}; for {set i [expr {$W($u) - 1}]} {$i >= 0} {incr i -1} { append b [string index $::INIT($u/r_reg\[$i\]) end] }; puts "KONST $what $::DIV $u $b" } }
'''


def fail(t):
    global bad; bad += 1; print('FAIL', t)


# ---- the numbers that the script really puts into the design
K = [(f'{os.path.basename(f)[:-3]}/{n}', int(w)) for f in sorted(glob.glob(R + '/soc/**/*.sv', recursive=True)) for w, n in re.findall(r'^\s*konst\s*#\(\s*(\d+)\s*,.*?\)\s+(u_k_\w+)\s*\(', open(f, errors='replace').read(), re.M)]
if len(K) < 7: fail(f'only {len(K)} konst found in the sources: {K}')
if not shutil.which('tclsh'): sys.exit('FAIL: this test needs tclsh')
t = MODEL + ''.join(f'set W({u}) {w}\n' for u, w in K) + f'set DIV 9.0\nset LONGEST 0\nsource {{{R}/fpga/soc_clock.tcl}}\n' + ''.join(f'fresh; set_soc_clock {d}; show set\n' for d in DIV)
LONG = (5.84, 5.99, 6.01, 6.24)                                         # (ns: the longest path of a routed design; best_soc_clock has to find the shortest period that is not shorter)
t += 'set_soc_clock 9.25; design_sheet /dev/stdout {}; set ::INIT([lindex [lsort [array names ::INIT *u_k_rate/r_reg*]] 0]) 1\'bx; if {[catch {konst_value u_k_rate 28} e]} { puts "REFUSED $e" }\n'
t += ''.join(f'set LONGEST {l}; set DIV 9.5; fresh; best_soc_clock; show best{l}\n' for l in LONG)
r = subprocess.run(['tclsh'], input=t, capture_output=True, text=True)
if r.returncode or r.stderr.strip(): fail('fpga/soc_clock.tcl: ' + r.stderr.strip()[:400])
N = {}; L = re.findall(r'^KONST (\S+) (\S+) (\S+) (\w+)$', r.stdout, re.M)
for what, d, u, b in L:
    d = float(d); hz = VCO / d; k = u.split('/')[-1]
    if 'x' in b: fail(f'{what} / {d}: {u} keeps the number of the synthesis' if set(b) == {'x'} else f'{what} / {d}: {u} has {len(b)} bits, not all are set: {b}'); continue
    v = int(b, 2); N.setdefault((what, d), {})[u] = v
    ok = {'u_k_rate': lambda: abs(v - hz) <= 0.5, 'u_k_mhz': lambda: 0 <= hz / 1e5 - v < 1, 'u_k_uart': lambda: abs(hz / v / 115200 - 1) < 0.0005, 'u_k_et0': lambda: abs(v * hz / 2**32 - 25.175e6) < 0.05,
          'u_k_et1': lambda: abs(v * hz / 2**32 - 28.322e6) < 0.05, 'u_k_ref': lambda: abs(v * hz / 2**32 - 14.31818e6) < 0.05}.get(k, lambda: False)      # (soc/konst.sv: what each number means)
    if not ok(): fail(f'{what}, 1500 MHz / {d} = {hz:.0f} Hz: {k} = {v}' + (f': {hz / v:.0f} baud' if k == 'u_k_uart' and v else ''))
if len(L) != len(K) * (len(DIV) + len(LONG)): fail(f'{len(L)} numbers came out of soc_clock.tcl, not {len(K) * (len(DIV) + len(LONG))}')
done = [float(d) for what, d, u, b in L if what == 'set' and u == L[0][2]]                                  # (each clock that was asked for, not another one twice)
if done != DIV: fail(f'set_soc_clock: asked for the dividers {DIV}, the design has {done}')
if 'DIVIDER 9.25\nRATE 162162162\nEND\nREFUSED konst ' not in r.stdout: fail('design_sheet: ' + ' / '.join(l for l in r.stdout.split('\n') if re.match('DIV|RATE|END|REF', l)))
for l in LONG:
    d = next((d for w, d in N if w == f'best{l}'), 0)
    if not l <= d / 1.5 < l + 0.125 / 1.5 + 1e-6: fail(f'best_soc_clock: a path of {l} ns gives the divider {d} (period {d / 1.5:.3f} ns)')
print(f'soc_clock.tcl: {len(K)} konst, {len(DIV)} dividers, {len(LONG)} designs with a longest path:', 'wrong' if bad else 'right')

# ---- the serial line with these numbers
r = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', 'fast', '-CFLAGS', '-O2', '-Wno-fatal', '-Wno-lint', '--no-timing', '--timescale-override', '1ns/1ps', '--top-module', 'console_uart', '-Mdir', 'sim/obj_console_uart', '-o', 'tb', 'soc/ku5p_pc_top.sv', 'sim/tb_console_uart.cpp'], cwd=R, capture_output=True, text=True)
if r.returncode: sys.exit((r.stdout + r.stderr)[-2500:])
ran = []
for (what, d), v in N.items():
    n = next((x for u, x in v.items() if u.endswith('/u_k_uart')), 0)
    if what != 'set': continue
    if not n: fail(f'no clocks for a bit with the divider {d}'); continue
    r = subprocess.run([R + '/sim/obj_console_uart/tb', str(VCO / d), str(n)], capture_output=True, text=True); print(r.stdout.strip()[-600:]); bad += r.returncode != 0; ran.append(d)
if sorted(ran) != DIV: fail(f'the serial line was tried with the dividers {sorted(ran)}, not with {DIV}')
print('FAIL' if bad else 'PASS'); sys.exit(bad != 0)
