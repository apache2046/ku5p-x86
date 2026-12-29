#!/usr/bin/env python3
"""test_mem_share.py: the arbiter of the DDR4 between the 3D card and the processor, with a memory that charges for changes between reads and writes (sim/tb_mem_share.cpp).
Two limits against each other: the 3D card has to get most of the memory when it always wants something (vd16 and vd17: too many changes of direction, Unreal 4 % slower on the board), and a write of
the processor must not wait for ever (up to vd15 it did as long as the 3D card had something to do). 1,024 clocks and four writes were chosen on the board: Unreal 31.1 pictures a second, with 512 clocks 30.5, with 64 29.1; vd15 30.3. The simulation gives the same numbers every time."""
import os, re, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); O = R + '/sim/obj_mem_share'; os.makedirs(O, exist_ok=True)
r = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', 'fast', '-CFLAGS', '-O3', '-Wno-fatal', '-Wno-lint', '-DSIMULATION', '--timescale-override', '1ns/1ps', '--top-module', 'ku5p_ddr4_bridge', '-Mdir', O, '-o', O + '/tb_mem_share',
                    R + '/soc/ku5p_ddr4_bridge.sv', R + '/sim/tb_mem_share.cpp'], capture_output=True, text=True)
if r.returncode: sys.exit('cannot be built:\n' + r.stderr[-1500:])
# writes and reads that the processor wants per 1000 clocks: accesses of the 3D card at least, writes of the processor at least, the longest wait of a write in clocks
CASES = {(0, 0): (225, 0, 0), (10, 20): (208, 3.0, 1200), (40, 40): (208, 3.0, 1200), (80, 0): (218, 3.0, 1200)}
bad = 0
for (w, rd), (g, cw, wait) in CASES.items():
    o = subprocess.run([O + '/tb_mem_share', str(w), str(rd), '1000000'], capture_output=True, text=True).stdout; x = dict((k, float(n)) for k, n in re.findall(r'(\w+) ([\d.]+)', o))
    if len(x) != 5: sys.exit(f'no result: {o[:200]!r}')
    E = [t for t, wrong in ((f'the 3D card gets {x["card"]:.1f}, at least {g} expected', x['card'] < g), (f'the processor gets {x["writes"]:.2f} writes, at least {cw} expected', x['writes'] < cw), (f'a write of the processor waits {x["longest"]:.0f} clocks, at most {wait} expected', x['longest'] > wait)) if wrong]
    print(f'the processor wants {w} writes and {rd} reads per 1000 clocks: 3D card {x["card"]:.1f}, processor {x["writes"]:.1f} and {x["reads"]:.1f}, {x["turns"]:.1f} changes of direction, longest wait of a write {x["longest"]:.0f}')
    for t in E: bad += 1; print('  WRONG:', t)
print('FAIL' if bad else 'PASS'); sys.exit(bad != 0)
