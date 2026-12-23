"""dse.py <build tag>: nets that phys_opt_design worked on after the placement, grouped by register or module, with the number of times"""
import collections, re, sys
from ku import *
t = open(f'{W}/.build/{sys.argv[1]}/vivado_build_ku5p_pc.log', errors='replace').read(); i = t.rfind('Post-place WNS'); C = collections.Counter()
print([l[:120] for l in t[i:].split('\n') if 'Estimated Timing Summary' in l][:1], [l[:120] for l in t[i:].split('\n') if 'Estimated Timing Summary' in l][-1:])
for m in re.finditer(r'Processed net (\S+?)[.\s]', t[i:]): n = re.sub(r'u_pc_soc/(u_cpu/)?', '', m[1]); C[re.sub(r'\[\d+\]|_\d+$|_n_0|_i_\d+|_repN|_replica', '', n)[:80]] += 1
for k, v in C.most_common(40): print(v, k)
