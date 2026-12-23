"""segstat.py: private copy of the tree with a probe that prints statistics of every segment load (register, mode, null, descriptor-cache hit, same selector); runs a few scenes"""
import collections, concurrent.futures as cf, os, re, shutil, subprocess, sys
from ku import *
R, C = S + '/v/seg', S + '/ck'
if not os.path.exists(f'{C}/sgs/tb_ckpt') or 'build' in sys.argv:
    shutil.rmtree(R, ignore_errors=True); os.makedirs(R); [shutil.copytree(f'{W}/{d}', f'{R}/{d}', ignore=shutil.ignore_patterns('obj*', 'tb_*[!p]')) for d in ('rtl', 'sim')]
    p = R + '/rtl/sys_unit.sv'; t = open(p).read(); a = "                sel = (op_q == SYS_LOAD_FAR) ? v2_q[15:0] : v1_q[15:0];\n"; assert t.count(a) == 1
    t = t.replace(a, a + '                $display("SEGL m%0d %0d %0s null%0d dc%0d same%0d cpl%0d pc%08x", op_q, aux_sel_q, vm_w ? "v86" : pe_w ? "pm" : "real", ((op_q == SYS_LOAD_FAR) ? v2_q[15:2] : v1_q[15:2]) == 14\'d0, dc_v_q[(op_q == SYS_LOAD_FAR) ? v2_q[6:3] : v1_q[6:3]] && (dc_mem[(op_q == SYS_LOAD_FAR) ? v2_q[6:3] : v1_q[6:3]][73:64] == ((op_q == SYS_LOAD_FAR) ? {v2_q[15:7], v2_q[2]} : {v1_q[15:7], v1_q[2]})), seg_q[aux_sel_q].sel == ((op_q == SYS_LOAD_FAR) ? v2_q[15:0] : v1_q[15:0]), cpl_q, pc_q);\n')
    a = "            sel       = m_rdata_q[15:0];\n            new_esp_q <= stk_sp_q;\n"; assert t.count(a) == 1
    t = t.replace(a, a + '            $display("SEGL m%0d %0d %0s null%0d dc%0d same%0d cpl%0d pc%08x", op_q, aux_sel_q, vm_w ? "v86" : pe_w ? "pm" : "real", m_rdata_q[15:2] == 14\'d0, dc_v_q[m_rdata_q[6:3]] && (dc_mem[m_rdata_q[6:3]][73:64] == {m_rdata_q[15:7], m_rdata_q[2]}), seg_q[aux_sel_q].sel == m_rdata_q[15:0], cpl_q, pc_q);\n'); open(p, 'w').write(t)
    print(sh(PY, '-B', S + '/t/ckb.py', R, 'sgs', cwd=S + '/t'))
def one(s):
    o = subprocess.run([f'{C}/sgs/tb_ckpt', '--ram', f'{C}/data/{s}.ram', '--regs', f'{C}/data/{s}.regs', '--warm', '300000', '--insns', '700000'], capture_output=True, text=True).stdout; return s, re.findall(r'SEGL m(\d+) (\d) (\w+) null(\d) dc(\d) same(\d) cpl(\d) pc(\w+)', o)
SEG = ['ES', 'CS', 'SS', 'DS', 'FS', 'GS']; OP = {'25': 'mov', '46': 'pop', '47': 'l?s'}
with cf.ThreadPoolExecutor(4) as ex:
    for s, L in ex.map(one, ['bota1_1', 'gdi_0', 'gdi_1', 'ra95_0', 'diablo_1', 'sc200_0', 'rab_2', 'dxdemo_1']):
        n = len(L) or 1; c = collections.Counter(OP[a] + ' ' + SEG[int(b)] for a, b, *_ in L)
        print(f'{s:10s} n={n:6d} | ' + ' '.join(f'{k}:{100 * v / n:.0f}%' for k, v in c.most_common(11)))
        print(f'{"":12s}mode ' + ' '.join(f'{k}:{100 * v / n:.0f}%' for k, v in collections.Counter(x[2] + ' cpl' + x[6] for x in L).most_common()) + f' | null {100 * sum(x[3] == "1" for x in L) / n:.0f}% | descriptor cache hit {100 * sum(x[4] == "1" or x[3] == "1" for x in L) / n:.1f}% | same selector {100 * sum(x[5] == "1" for x in L) / n:.0f}% | distinct pcs {len({x[7] for x in L})}', flush=True)
