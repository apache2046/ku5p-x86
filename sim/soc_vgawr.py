#!/usr/bin/env python3
"""tests/dos/vgawr.asm in the SoC simulator: clocks for each write into the window at A0000h, by display mode and kind of write.   soc_vgawr.py [--check] [simulator ...]"""
import concurrent.futures as cf, os, re, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def run(q):
    tb, k = q
    with tempfile.TemporaryDirectory() as td:
        subprocess.run(['nasm', '-f', 'bin', '-DBOOT', f'-DONLY={k}', ROOT + '/tests/dos/vgawr.asm', '-o', td + '/m.img'], check=True); open(td + '/m.img', 'ab').write(b'\0' * (1 << 20))
        o = subprocess.run([tb, '--disk', td + '/m.img', '--no-post', '--stop-on', '#', '--max-cycles', '60000000'], capture_output=True, text=True, cwd=ROOT).stdout
    return {re.sub(r'\s+', ' ', a).strip(): float(b) for a, b in re.findall(r'^\[CON\] (\S+ +\S.*?) +(\d+\.\d\d)$', o, re.M)} or {'no answer': o[-600:]}


if __name__ == '__main__':
    T = [a for a in sys.argv[1:] if a != '--check'] or [ROOT + '/soc/sim/tb_pc_soc']
    with cf.ThreadPoolExecutor(6) as ex: Q = list(ex.map(run, [(t, k) for t in T for k in range(6)]))
    R = [dict(x for q in Q[6 * i:6 * i + 6] for x in q.items()) for i in range(len(T))]
    for k in R[0]: print(f'  {k:32}', '  '.join(f'{r.get(k, 0):8.2f}' if isinstance(r.get(k, 0), float) else str(r.get(k)) for r in R))
    if '--check' in sys.argv:                                            # (before the posted writes: 7, 8 and 10 clocks)
        lim = lambda k: 5.6 if re.match(r'(X|12h) rep stosd', k) else 2.6
        bad = [f'{k}: {v}' for k, v in R[0].items() if not isinstance(v, float) or not 0 < v <= lim(k)]; print('too slow:' if bad else 'as fast as it should be', bad or '', len(R[0]), 'loops'); sys.exit(bool(bad) or len(R[0]) != 18)
