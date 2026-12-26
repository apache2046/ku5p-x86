"""gtrace_cut.py RAWLOG NAME LABEL:FIRSTFRAME:COUNT ... : cuts windows out of a raw log (gtrace_src.c) -> voodoo/trace/<NAME>_<LABEL>.vdt (format: trace/README.md)
INIT = everything up to the opening of the window as it was written; STATE = what is still in force at the first frame: last value of every register, palette and table entry, and the texture words that triangles of the window can
read (last value of every place in the texture memory); FRAMES = the frames complete and in order."""
import sys
import numpy as np
import labpath
from gtrace_lib import *
O = labpath.LAB + '/voodoo/trace'


def lastkeep(key, at):
    """positions of the last record of every key, in order of time"""
    o = np.argsort(key, kind='stable'); k = key[o]; e = np.append(k[1:] != k[:-1], True) if len(k) else np.zeros(0, bool); return np.sort(at[o[e]])


def tex_used(g, t):
    """bytes of the texture memory that the triangles t can read"""
    used = np.zeros(1 << 22, bool); S = [g.last(r, t, 0) for r in (0x300, 0x304, 0x30c, 0x310, 0x314, 0x318)]; on = (g.last(0x104, t) >> 27) & 1 == 1
    for m, l, *b in np.unique(np.stack(S, 1)[on], axis=0) if on.any() else []:
        multi = l >> 24 & 1 and l >> 28 == 0
        for lod in range(min(int(l) >> 2 & 15, 8), min((int(l) >> 8 & 15) + (int(l) >> 19 & 1), 8) + 1):           # (the LOD is limited to LODmin..LODmax; a split map reads the next level)
            r = tex_level(int(m), int(l), int(b[min(lod, 3)] if multi else b[0]), lod)
            if r: used[np.arange(r[0], r[0] + r[1]) & 0x3FFFFF] = True
    return used


def tex_addr(g, x):
    """texture memory address (byte) and number of bytes of the texture writes x (record numbers); -1: goes nowhere"""
    m, l, b = (g.last(r, x, 0) for r in (0x300, 0x304, 0x30c)); off = g.off[x] - 0x800000; ad = np.full(len(x), -1, np.int64); nb = np.full(len(x), 4, np.int64); q = np.stack([m & 0x80000F00, l & 0x07FC0000, b], 1); U, inv = np.unique(q, axis=0, return_inverse=True); inv = inv.reshape(-1)
    order = np.argsort(inv, kind='stable'); cut = np.searchsorted(inv[order], np.arange(len(U) + 1))
    for k, (M, Lo, B) in enumerate(U):
        i = order[cut[k]:cut[k + 1]]; o = off[i]; assert not (Lo >> 24 & 1), 'multi-base download'; assert not (Lo >> 25 & 3), 'swizzled download'
        two = int(M) >> 11 & 1; w, h = tex_dims(int(Lo))
        for lod in np.unique(o >> 17):
            if lod > 8: continue
            r = tex_level(int(M), int(Lo), int(B), int(lod))
            if not r: continue
            j = i[(o >> 17) == lod]; oo = off[j]; T = (oo >> 9 & 255).astype(np.int64); s = ((oo >> 2 & 127) * 2 if two else (oo >> 2 & 63) * 4 if int(M) >> 31 else (oo >> 3 & 63) * 4).astype(np.int64); W, H = max(w >> int(lod), 1), max(h >> int(lod), 1); z = 2 if two else 1
            ok = (T < H) & (s < W); ad[j[ok]] = (r[0] + T[ok] * W * z + s[ok] * z) & 0x3FFFFF; nb[j[ok]] = np.minimum(4, W * z)
    return ad, nb


def state(g, w0, s, t):
    """records (n, 2) that bring the card to the state before record s"""
    R = np.arange(w0, s); out = []; reg = g.reg[w0:s]; mem = g.isreg[w0:s]; d = g.d[w0:s]; off = g.off[w0:s]
    hw = (mem & (reg >= 0x200) & (reg < 0x300)) | (g.kind[w0:s] == KIND_CFG); out.append(g.a[R[hw]])                          # timing, gamma: as written
    tab = mem & (reg >= 0x324) & (reg < 0x384); pal = tab & (d >> 31 == 1); k = off.astype(np.int64) << 8 | np.where(pal, 128 | (d >> 24 & 127), 0); out.append(g.a[lastkeep(k[tab], R[tab])])
    x = np.flatnonzero(g.istex[:s] & (g.off[:s] < 0xA00000)); ad, nb = tex_addr(g, x); used = tex_used(g, t); c = np.concatenate([[0], np.cumsum(used)]); hit = (ad >= 0) & (c[np.minimum(ad + nb, 1 << 22)] > c[np.maximum(ad, 0)]); x, ad = x[hit], ad[hit]
    x = lastkeep(ad, x); m, l, b = (g.last(r, x, 0) for r in (0x300, 0x304, 0x30c)); q = np.stack([m, l, b], 1); new = np.append(True, (q[1:] != q[:-1]).any(1)) if len(x) else np.zeros(0, bool); P = []
    st = np.flatnonzero(new)
    for i, j in zip(st, np.append(st[1:], len(x))): P += [np.array([[0x0F000B0C, q[i, 2]], [0x0F000B00, q[i, 0]], [0x0F000B04, q[i, 1]]], np.uint32), g.a[x[i:j]]]
    out += P; ntex = len(x)
    oth = mem & ~tab & ~((reg >= 0x200) & (reg < 0x300)) & ~np.isin(reg, (0x80, 0x100, 0x120, 0x124, 0x128)); out.append(g.a[lastkeep(off[oth].astype(np.int64), R[oth])]); return np.concatenate(out).astype(np.uint32), ntex, int(used.sum())


def cut(g, name, lab, f0, nf):
    end = lambda f: g.swap[f] + 2 if f >= 0 else 0                        # behind the swap and its mark
    s, e = end(f0 - 1), end(f0 + nf - 1); op = np.flatnonzero((g.kind == KIND_MARK) & (g.off == 4)); w0 = op[op < s][-1] + 1; early = np.arange(0, w0); early = early[g.kind[early] != KIND_MARK]; early = early[~((g.istex | g.par)[early] & (early > 20000))]
    t = g.tri[(g.tri >= s) & (g.tri < e)]; init = g.a[early]; S, ntex, used = state(g, w0, s, t); F = g.a[s:e]; h = np.zeros(48 + 8 * nf, np.uint32); at = lambda r: int(g.last(r, np.array([s]))[0])
    dim = at(0x20c); i2 = at(0x218); i1 = at(0x214); ms = g.d[(g.kind == KIND_MARK) & (g.off == 1)]
    h[:21] = [0x31544456, 1, 4 * len(h), len(init) + len(S) + len(F), len(init), len(S), len(F), nf, (dim & 0x3FF) + 1, dim >> 16 & 0x3FF, f0, len(g.swap), at(0x210), i1, i2, at(0x21c), at(0x200), dim, f0, (i2 >> 11 & 0x1FF) << 12, (i1 >> 4 & 15) * 2]
    b = name.encode()[:60]; h[32:32 + 16] = np.frombuffer(b.ljust(64, b'\0'), np.uint32)
    for k in range(nf):
        a, z = end(f0 + k - 1), end(f0 + k); c = lambda w: int(np.count_nonzero(w[a:z])); h[48 + 8 * k:56 + 8 * k] = [len(init) + len(S) + a - s, z - a, np.count_nonzero((g.tri >= a) & (g.tri < z)), c(g.isreg), c(g.istex), c(g.islfb), c(g.reg == 0x124), int(ms[f0 + k] - ms[f0 + k - 1]) if f0 + k else 0]
    f = f'{O}/{name}_{lab}.vdt'
    with open(f, 'wb') as o: o.write(h.tobytes()); [o.write(x.astype('<u4').tobytes()) for x in (init, S, F)]
    print(f, 'init', len(init), 'state', len(S), f'(texture words {ntex}, texture bytes in reach {used})', 'frames', len(F), 'triangles', [int(h[50 + 8 * k]) for k in range(nf)], 'texture words loaded', [int(h[52 + 8 * k]) for k in range(nf)])


if __name__ == '__main__':
    g = Log(raw(sys.argv[1]))
    for w in sys.argv[3:]: l, a, n = w.split(':'); cut(g, sys.argv[2], l, int(a), int(n))
