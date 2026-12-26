#!/usr/bin/env python3
"""test_voodoo_card.py [seed]: the Voodoo card (soc/voodoo, chip: soc/vendor/zsst): its command queue; its way to the memory alone with random traffic (sim/ut/voodoo_mem_tb.sv), then the card with a memory of its own (sim/ut/voodoo_card_tb.sv)"""
import glob, os, subprocess, sys
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__))); Z = 'soc/vendor/zsst/'; seed = sys.argv[1] if len(sys.argv) > 1 else '1'; bad = 0
k = [Z + 'sst1_pkg.sv', Z + 'generated/sst1_regs_pkg.sv', Z + 'generated/sst1_tmu_tables_pkg.sv']; v = [os.path.relpath(x, R) for d in ('', 'frontend/', 'fbi/', 'tmu/', 'video/') for x in sorted(glob.glob(f'{R}/{Z}{d}*.sv')) if not x.endswith('_pkg.sv')]
for tb, S in (('voodoo_fifo_tb', [k[0], k[1], Z + 'frontend/sst1_addr_decode.sv', Z + 'frontend/sst1_pci_fifo.sv']), ('voodoo_mem_tb', [k[0], 'soc/voodoo/voodoo_mem.sv']), ('voodoo_card_tb', [*k, *v, 'soc/voodoo/voodoo_mem.sv', 'soc/voodoo/voodoo_card.sv'])):
    o = f'{R}/sim/obj_{tb}'
    r = subprocess.run(['verilator', '--binary', '--timing', '-j', '6', '-O3', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-DSIMULATION', '--top-module', tb, '-Mdir', o, '-o', 'tb', 'soc/vid_mem_port.sv', *S, f'sim/ut/{tb}.sv'], cwd=R, capture_output=True, text=True)
    if r.returncode: sys.exit('\n'.join(l for l in (r.stdout + r.stderr).split('\n') if 'rror' in l)[:3000])
    r = subprocess.run([o + '/tb', f'+verilator+seed+{seed}'], capture_output=True, text=True); L = [l for l in r.stdout.strip().split('\n') if not l.startswith('- ')]; ok = any(l.startswith('PASS') for l in L); bad += not ok; print(tb, '|', '\n    '.join(L[:8] + L[8:][-1:]) or f'no output, exit {r.returncode}', flush=True)
sys.exit(bad != 0)
