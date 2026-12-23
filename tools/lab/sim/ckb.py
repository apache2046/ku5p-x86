"""ckb.py <source tree> <name> [verilator args]: build the checkpoint simulator ck/<name>/tb_ckpt from a source tree"""
import os, re, sys
from ku import *
R, n = sys.argv[1:3]; O = f'{S}/ck/{n}'; os.makedirs(O, exist_ok=True)
L = 'x86_k62_pkg int_alu int_muldiv bpu l1i_cache l1d_cache l2_uram_cache x87_expand x87_divsqrt_rom x87_trans_rom x87_trans mmx_unit x87_fpu lfb_rbuf lsu x86_len_dec x86_uop_dec ucode_seq uop_cache fetch_decode sys_unit mmu_tlb free_ring ooo_backend x86_k62_top'.split()
f = [f'rtl/{x}.sv' for x in L if os.path.exists(f'{R}/rtl/{x}.sv')]
t = sh('verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', 'fast', '--x-initial', 'fast', '-CFLAGS', '-O3 -march=native -fno-math-errno', '-Wno-fatal', '-Wno-lint', '-DSIMULATION',
       '--top-module', 'x86_k62_top', '-Mdir', O + '/obj', '-o', O + '/tb_ckpt', *sys.argv[3:], *f, 'sim/tb_ckpt.cpp', cwd=R, timeout=3000)
open(O + '/build.log', 'w').write(t)
print('built ' + O if os.path.exists(O + '/tb_ckpt') and not re.search('%Error', t) else 'FAILED\n' + '\n'.join([l for l in t.split('\n') if 'rror' in l][:12]))
