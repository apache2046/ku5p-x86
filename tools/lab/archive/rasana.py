"""rasana.py <build> <warm> <insns> <scene>...: wrongly predicted returns: where, and how the true target relates to the return stack"""
import collections, concurrent.futures as cf, re, subprocess, sys
from ku import *
b, w, n = sys.argv[1:4]; C = S + '/ck'
def run(s): return s, subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{s}.ram', '--regs', f'{C}/{s}.regs', '--warm', w, '--insns', n, '--det'], capture_output=True, text=True).stdout
with cf.ThreadPoolExecutor(6) as ex: A = list(ex.map(run, sys.argv[4:]))
for s, o in A:
    K = collections.Counter(); P = collections.Counter(); R = collections.Counter(); last = {}; nr = 0; rt = 0
    for l in o.split('\n'):
        if l.startswith('SYSREDIR'): nr += 1; last['redir'] = l.split('=')[1]
        elif l.startswith('SYSFLUSH'):
            m = re.search(r'top=(\w+) m1=(\w+)', l); r = last.get('redir')
            if r: R['target is the top' if m[1] == r else 'target is the next one' if m[2] == r else 'other'] += 1; last['redir'] = None
        elif l.startswith('RETMISS'):
            f = dict(re.findall(r'(\w+)=(\w+)', l)); T = f['to']; k = next((x for x in ('m0', 'm1', 'm2', 'm3', 'up', 'up2') if f[x] == T), 'nowhere'); K[k] += 1; P[f['pc'], k] += 1
    tot = sum(K.values()); print(f'== {s}: {tot} wrong returns: ' + ', '.join(f'{k} {v}' for k, v in K.most_common())); print('   most:', ' '.join(f'{p}:{k}x{v}' for (p, k), v in P.most_common(8))); print(f'   {nr} system redirects, target against the return stack:', dict(R))
