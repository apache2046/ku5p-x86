"""alive.py [n]: is the CPU of the board going on? retired instructions, clocks, flushes and program counters over n seconds (JTAG)"""
import collections, sys, time
sys.path.insert(0, '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools'); import ku5_jtag_probe as k
j = k.FtdiJtag()
try:
    for q in range(int(sys.argv[1]) if len(sys.argv) > 1 else 3):
        a = j.read_fps_pmu_snapshot(); C = collections.Counter(); t1 = time.time()
        while time.time() - t1 < 1: C[j.user4_xfer(0)[1]] += 1
        e = j.read_fps_pmu_snapshot(); n = (e[0][4] - a[0][4]) & 0xffffffff; cy = (e[2][0] - a[2][0]) & 0xffffffff; f = [(e[3][i] - a[3][i]) & 0xffffffff for i in range(7)]
        print(f'instructions {n:,} clocks {cy:,} ipc {n / max(1, cy):.4f} flushes {f} | ' + ' '.join(f'{p:08x}:{c}' for p, c in C.most_common(8)), flush=True)
finally: j.close()
