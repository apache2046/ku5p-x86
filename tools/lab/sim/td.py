"""td.py <build> <insns> <scene>...: top-down counters of checkpoints side by side"""
import concurrent.futures as cf, subprocess, sys, labpath
C = labpath.LAB + '/ck'; b, n = sys.argv[1:3]
def go(s): return subprocess.run([f'{C}/{b}/tb_ckpt', '--ram', f'{C}/{s}.ram', '--regs', f'{C}/{s}.regs', '--warm', '300000', '--insns', n, '--det'], capture_output=True, text=True).stdout
with cf.ThreadPoolExecutor(5) as ex: R = list(ex.map(go, sys.argv[3:]))
for s, o in zip(sys.argv[3:], R): open(f'{C}/h/td_{s.replace("/", "_")}.txt', 'w').write(o); print('=====', s); print('\n'.join(l[:700] for l in o.split('\n') if l and not l.startswith('[')))
