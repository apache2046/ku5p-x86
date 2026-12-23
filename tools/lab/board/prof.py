"""prof.py <seconds> <out.npy> [n blocks]: statistical profile of the running machine: samples by JTAG (last retired linear address, CPL, halted), as fast as the cable allows;
prints the share of the modules and of the hottest 64-byte blocks. Compare with a disassembly of a checkpoint (t/ckdis.py)"""
import collections, sys, time
sys.path.insert(0, '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/')
import numpy as np, ku5_jtag_probe as k
T = float(sys.argv[1]); out = sys.argv[2]; nb = int(sys.argv[3]) if len(sys.argv) > 3 else 40; j = k.FtdiJtag(); L = []; t0 = time.time()
try:
    while time.time() - t0 < T: w = j.user4_xfer(0); L.append(w[:8])
finally: j.close()
a = np.array(L, dtype=np.uint32); np.save(out, a); d = time.time() - t0; pc = a[:, 1]; cpl = a[:, 2] >> 23 & 3; hlt = a[:, 0] >> 15 & 1; mm = a[:, 0] >> 13 & 1
print(f'{len(a)} samples in {d:.1f} s ({len(a) / d:.0f} per second); CPL0 {100 * (cpl == 0).mean():.1f}%, halted {100 * hlt.mean():.1f}%, device access pending {100 * mm.mean():.1f}%')
def mod(p):
    p = int(p)
    return 'BIOS/DOS' if p < 0x110000 else 'program 004xxxxx-' if 0x400000 <= p < 0x1000000 else f'{p >> 20:03x}xxxxx' if p < 0x80000000 else '8xx-BFExxxxx' if p < 0xbff00000 else 'BFFxxxxx KERNEL32..' if p < 0xc0000000 else 'Cxxxxxxx VMM/VxD'
C = collections.Counter(map(mod, pc)); print('  '.join(f'{m}: {100 * c / len(pc):.1f}%' for m, c in C.most_common(14)))
B = collections.Counter((pc >> 6).tolist()); print('hottest 64-byte blocks:'); X = [f'{b << 6:08x} {100 * c / len(pc):.1f}%' for b, c in B.most_common(nb)]
for i in range(0, len(X), 8): print('  ' + '   '.join(X[i:i + 8]))
