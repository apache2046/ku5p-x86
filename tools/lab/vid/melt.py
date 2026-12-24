"""melt.py <recording.npy> <first> <last>: the opening melt of Doom: start delay of each of the 160 columns from the picture, compared with the sequence that Doom's random table gives from each of the 256 positions.
y[0] = -(rnd%16); y[i] = y[i-1] + rnd%3 - 1, limited to -15..0; a column then moves 1, 2, 4, 8, 16, 8, 8, ... rows a tic"""
import sys, numpy as np
RND = [0, 8, 109, 220, 222, 241, 149, 107, 75, 248, 254, 140, 16, 66, 74, 21, 211, 47, 80, 242, 154, 27, 205, 128, 161, 89, 77, 36, 95, 110, 85, 48, 212, 140, 211, 249, 22, 79, 200, 50, 28, 188, 52, 140, 202, 120, 68, 145, 62, 70, 184, 190, 91, 197, 152, 224, 149, 104, 25, 178, 252, 182, 202, 182, 141, 197, 4, 81, 181, 242, 145, 42, 39, 227, 156, 198, 225, 193, 219, 93, 122, 175, 249, 0, 175, 143, 70, 239, 46, 246, 163, 53, 163, 109, 168, 135, 2, 235, 25, 92, 20, 145, 138, 77, 69, 166, 78, 176, 173, 212, 166, 113, 94, 161, 41, 50, 239, 49, 111, 164, 70, 60, 2, 37, 171, 75, 136, 156, 11, 56, 42, 146, 138, 229, 73, 146, 77, 61, 98, 196, 135, 106, 63, 197, 195, 86, 96, 203, 113, 101, 170, 247, 181, 113, 80, 250, 108, 7, 255, 237, 129, 226, 79, 107, 112, 166, 103, 241, 24, 223, 239, 120, 198, 58, 60, 82, 128, 3, 184, 66, 143, 224, 145, 224, 81, 206, 163, 45, 63, 90, 168, 114, 59, 33, 159, 95, 28, 139, 123, 98, 125, 196, 15, 70, 194, 253, 54, 14, 109, 226, 71, 17, 161, 93, 186, 87, 244, 138, 20, 52, 123, 251, 26, 36, 17, 46, 52, 231, 232, 76, 31, 221, 84, 37, 216, 165, 212, 106, 197, 242, 98, 43, 39, 175, 254, 145, 190, 84, 118, 222, 187, 136, 120, 163, 236, 249]
assert len(RND) == 256
STEP = [0]
while STEP[-1] < 200: y = STEP[-1]; STEP.append(min(200, y + (y + 1 if y < 16 else 8)))
POS = {y: n for n, y in enumerate(STEP)}
def seq(s):
    p = s; Y = []
    p = (p + 1) & 255; Y.append(-(RND[p] % 16))
    for i in range(1, 160):
        p = (p + 1) & 255; v = Y[-1] + RND[p] % 3 - 1; Y.append(0 if v > 0 else -15 if v == -16 else v)
    return np.array(Y)
SEQ = [seq(s) for s in range(256)]; B = np.load(sys.argv[1], mmap_mode='r'); out = {}
for f in range(int(sys.argv[2]), int(sys.argv[3]) + 1):
    a = np.asarray(B[f]); a = a[:, ::2] if a.shape[1] == 640 else a; blk = (a[:, ::2] == 0) & (a[:, 1::2] == 0); bad = 0; n = np.zeros(160, int)
    for i in range(160):                                       # first row from which everything is black
        k = np.flatnonzero(~blk[:, i]); h = k[-1] + 1 if len(k) else 0
        c = [y for y in STEP if y >= h]; y = c[0]; bad += y - h > 3; n[i] = POS[y]      # (a dark pixel of the new picture at the edge: up to 3 rows)
    if n.max() == 0 or n.min() >= len(STEP) - 1: continue
    m = (n > 0) & (n < len(STEP) - 1); best = []
    for s in range(256):                                       # n[i] = T + y[i] for the columns that move already
        d = n[m] - SEQ[s][m]; T = np.bincount(d - d.min()).argmax() + d.min(); ok = np.where(m, n == T + SEQ[s], T + SEQ[s] <= 0 if n.max() < len(STEP) - 1 else True); best.append((int(ok.sum()), s, int(T)))
    best.sort(reverse=True); out[f] = best[0]; print(f'frame {f:4}: position {best[0][1]:3} of the table, tic {best[0][2]:3}: {best[0][0]:3} of 160 columns as computed (second best position {best[1][1]}: {best[1][0]}); columns moving {m.sum()}')
