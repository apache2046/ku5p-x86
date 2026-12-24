"""pullres.py: read the board's disk through my server and compare the results of the applications with the QEMU references (checksums)"""
import os, labpath; labpath.cd('board')
import glob, re, subprocess, sys
env = dict(os.environ, P='8650', MTOOLS_SKIP_CHECK='1'); A = (labpath.LAB + '/apps'); O = 'resapps'; os.makedirs(O, exist_ok=True)
print(subprocess.run([sys.executable, '-B', 'pull.py', 'img/peek.img'], env=env, capture_output=True, text=True).stdout.strip()[-80:])
F = {'winamp': ['WINAMP/RESULT.TXT'], 'mpeg2dec': ['MPEG2DEC/RESULT.TXT'], 'xvid': ['XVID/RESULT.TXT', 'XVID/XB0.TXT'], 'vdub': ['VDUB/RESULT.TXT'], 'lame': ['LAME/RESULT.TXT'], 'crafty': ['CRAFTY/RESULT.TXT'], 'prime95': ['PRIME95/RESULT.TXT', 'PRIME95/SELFTEST.TXT', 'PRIME95/LL.TXT'], 'mplayer': ['MPLAYER/MD5.LOG', 'MPLAYER/BENCH.LOG'], 'dosbench': ['DOSBENCH/MMXSPEED/MMXRES.TXT']}
for n, fs in F.items():
    for f in fs:
        o = f'{O}/{n}_{f.split("/")[-1]}'
        if os.path.exists(o): os.remove(o)
        subprocess.run(['mcopy', '-n', '-o', '-i', 'img/peek.img@@314572800', '::/' + f, o], env=env, capture_output=True)
        if not os.path.exists(o): print(f'{n}: {f} is not there yet'); continue
        t = open(o, errors='replace').read(); m = f'{A}/{n}/ref/mmx_{f.split("/")[-1]}'; r = open(m, errors='replace').read() if os.path.exists(m) else ''
        c = lambda x: dict(re.findall(r'(\S+)\s+size \d+\s+crc32 ([0-9a-f]{8})', x)); a, b = c(t), c(r); bad = [k for k in a if b.get(k.split('\\')[-1], b.get(k)) != a[k]]
        print(f'=== {n} {f}: {len(a)} checksums, different from the reference: {bad or "none"}' + (f', missing: {sorted(set(b) - set(a))}' if set(b) - set(a) else '')); print('\n'.join(l.rstrip()[:150] for l in t.split('\n') if re.search(r'elapsed|fps|BENCHMARKs|nodes|ERROR|TIME|decode ms|MOPS|  [ME]  |Self-test', l))[:2600])
os.remove('img/peek.img')
