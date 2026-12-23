"""pipc.py <n> <seconds>: RUNPI <n>; every 5 s: flushes by kind and the most frequent PCs (JTAG)"""
import collections, re, subprocess, sys, time
import run, sc
sys.path.insert(0, '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools'); import ku5_jtag_probe as k
b = sc.b; run.start('command', b); time.sleep(2.5); b.type('d:\n', 0.03); b.type('cd \\erag\\superpi\n', 0.03); b.type(f'runpi {sys.argv[1]}\n', 0.03); t0 = time.time()
j = k.FtdiJtag(); D = collections.Counter()
try:
    while time.time() - t0 < float(sys.argv[2]):
        a = j.read_fps_pmu_snapshot(); C = collections.Counter(); t1 = time.time()
        while time.time() - t1 < 4: C[j.user4_xfer(0)[1]] += 1
        e = j.read_fps_pmu_snapshot(); n = (e[0][4] - a[0][4]) & 0xffffffff; cy = (e[2][0] - a[2][0]) & 0xffffffff; f = [(e[3][i] - a[3][i]) & 0xffffffff for i in range(7)]
        print(f'{time.time() - t0:5.0f} s ipc {n / max(1, cy):.3f} flush/kI cond {1000 * f[0] / n:.1f} mmu {1000 * f[4] / n:.1f} | ' + ' '.join(f'{p:08x}:{c}' for p, c in C.most_common(9)), flush=True)
        if 1000 * f[4] / n > 10: D.update(C)
finally: j.close()
print('while the MMU flushes:', ' '.join(f'{p:08x}:{c}' for p, c in D.most_common(40))); b.type('exit\n', 0.03)
