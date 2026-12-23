"""lmcov.py <jobs> <seeds>: how often does a load in the AGU report an exception in the clock in which a parked load reports its miss? copy v/lmcov of clk6 with a counter, random programs with many page misses"""
import os, re, shutil, subprocess, sys
from ku import *
D = S + '/v/lmcov'; sh('rsync', '-a', '--delete', '--exclude', '.git', '--exclude', '.build', '--exclude', 'obj*', '--exclude', 'out', S + '/v/clk6/', D + '/')
p = D + '/rtl/ooo_backend.sv'; t = open(p).read(); a = "        spec_lm_v_q     <= spk && ld_exm_exc_v;\n"; assert t.count(a) == 1
t = t.replace(a, a + "        if (spk && ld_exm_exc_v) $display(\"LMHIT lm=%b miss=%b tlb=%b cross=%b fault=%b\", spec_lm_v_q, sld_miss, agu_ld_tlb_miss, agu_ld_cross, agu_ld_fault);\n        if (ld_exm_exc_v) $display(\"EXMEXC\");\n        if (sld_miss) $display(\"SLDMISS\");\n"); open(p, 'w').write(t)
o = sh('make', '-C', D, 'build', timeout=900); print('built' if os.path.exists(D + '/sim/tb_k62') else o[-800:])
