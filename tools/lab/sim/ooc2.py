"""ooc2.py <name> <vm> <module>[,<module>] <tree>[@<git rev>] ...: out-of-context synthesis of modules of several trees / revisions (area, estimated timing); blocks until done
   results: .build/ooc_<name>/fpga/{util,tim}_<module>_<i>.rpt; prints LUT / FF / DSP / CARRY / worst slack"""
import os, shutil, subprocess, sys, time
from ku import *
name, vm, mods, trees = sys.argv[1], sys.argv[2], sys.argv[3].split(','), sys.argv[4:]
D = f'{W}/.build/ooc_{name}/fpga'; shutil.rmtree(os.path.dirname(D), ignore_errors=True); os.makedirs(D)
F = {'l2_uram_cache': 'l2_uram_cache', 'l1i_cache': 'l1i_cache', 'x87_fpu': 'x87_divsqrt_rom x87_trans_rom x87_trans mmx_unit x87_fpu', 'x87_trans': 'x87_trans_rom x87_trans', 'ooo_backend': 'int_alu int_muldiv free_ring ooo_backend', 'free_ring': 'free_ring', 'x86_uop_dec': 'x86_uop_dec', 'x86_len_dec': 'x86_len_dec', 'mmx_mul': 'mmx_unit', 'mmx_alu': 'mmx_unit',
     'fetch_decode': 'x86_len_dec x86_uop_dec ucode_seq uop_cache fetch_decode', 'sys_unit': 'sys_unit', 'lsu': 'x87_expand lsu', 'int_muldiv': 'int_muldiv', 'ucode_seq': 'ucode_seq', 'uop_cache': 'uop_cache', 'l1d_cache': 'l1d_cache', 'bpu': 'bpu', 'mmu_tlb': 'mmu_tlb', 's3_accel': None}
T = ['set_param general.maxThreads 8']
for i, t in enumerate(trees):
    t, _, rev = t.partition('@'); R = f'{D}/r{i}'; os.makedirs(R)
    def get(p):
        return subprocess.run(['git', '-C', t, 'show', f'{rev}:{p}'], capture_output=True, text=True).stdout if rev else open(f'{t}/{p}').read() if os.path.exists(f'{t}/{p}') else ''
    for m in mods:
        fs = ['soc/vendor/s3/s3_accel.sv'] if m == 's3_accel' else [f'rtl/{f}.sv' for f in ['x86_k62_pkg'] + F[m].split()]; L = []
        for p in fs:
            x = get(p)
            if x: open(f'{R}/{os.path.basename(p)}', 'w').write(x); L.append(f'r{i}/{os.path.basename(p)}')
        for g in ('rtl', 'rtl/rom'):
            if not rev and os.path.isdir(f'{t}/{g}'):
                for q in os.listdir(f'{t}/{g}'):
                    if q.endswith(('.mem', '.hex', '.svh', '.vh')): shutil.copy(f'{t}/{g}/{q}', R)
        T += ['close_project -quiet', 'create_project -in_memory -part xcku5p-ffvb676-2-i', f'read_verilog -sv {{{" ".join(L)}}}', f'synth_design -top {m} -part xcku5p-ffvb676-2-i -mode out_of_context -directive AreaOptimized_high -flatten_hierarchy rebuilt -no_timing_driven',
              'create_clock -period 6.25 [get_ports clk] -quiet', 'opt_design -directive ExploreArea -quiet',
              f'puts ">>> RESULT {m} tree{i} LUT [llength [get_cells -hier -filter {{REF_NAME =~ LUT*}}]] FF [llength [get_cells -hier -filter {{REF_NAME =~ FD*}}]] DSP [llength [get_cells -hier -filter {{REF_NAME =~ DSP48E2}}]] CARRY [llength [get_cells -hier -filter {{REF_NAME =~ CARRY8}}]] slack [get_property SLACK [get_timing_paths -max_paths 1]]"',
              f'report_utilization -hierarchical -hierarchical_depth 4 -file util_{m}_{i}.rpt', f'report_timing -max_paths 10 -nworst 1 -file tim_{m}_{i}.rpt', f'puts ">>> [lindex [split [report_utilization -return_string] "\\n"] 34]"']
open(D + '/run.tcl', 'w').write('\n'.join(T) + '\n'); t0 = time.time()
subprocess.run([W + '/fpga/snap_build.sh', f'ooc_{name}'], cwd=W, env={**os.environ, 'VM': vm, 'TCL': 'run.tcl', 'NOSNAP': '1'}, capture_output=True, text=True)
L = open(f'{W}/.build/ooc_{name}/vivado_run.log', errors='replace').read().split('\n'); print(f'{time.time() - t0:.0f} s'); print('\n'.join(l for l in L if l.startswith(('>>>', 'ERROR', 'exit'))))
import re
for i, t in enumerate(trees):
    for m in mods:
        p = f'{D}/util_{m}_{i}.rpt'
        if os.path.exists(p):
            l = next((x for x in open(p) if re.match(r'\|\s*' + m + r'\s', x)), ''); c = [x.strip() for x in l.split('|')]; print(m, t, 'total LUTs', c[3] if len(c) > 3 else '?', 'logic', c[4] if len(c) > 4 else '?', 'lutram', c[5] if len(c) > 5 else '?', 'FF', c[7] if len(c) > 7 else '?')
