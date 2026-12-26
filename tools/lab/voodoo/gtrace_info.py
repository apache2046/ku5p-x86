#!/usr/bin/env python3
"""gtrace_info.py FILE.vdt ... [--states N]: reads .vdt files (format: README.md) and prints per frame: triangles, writes by kind, texture upload bytes, histogram of the triangle areas, and the values of
fbzMode, alphaMode, fogMode, textureMode, tLOD, fbzColorPath with their share of the triangles and of the area (= pixels before clipping and depth test). Needs numpy. As a module: load(), Log, tex_level()."""
import sys
import numpy as np
REG = {0x080: 'triangleCMD', 0x100: 'ftriangleCMD', 0x104: 'fbzColorPath', 0x108: 'fogMode', 0x10c: 'alphaMode', 0x110: 'fbzMode', 0x114: 'lfbMode', 0x118: 'clipLeftRight', 0x11c: 'clipLowYHighY', 0x120: 'nopCMD', 0x124: 'fastfillCMD', 0x128: 'swapbufferCMD',
       0x12c: 'fogColor', 0x130: 'zaColor', 0x134: 'chromaKey', 0x140: 'stipple', 0x144: 'color0', 0x148: 'color1', 0x200: 'fbiInit4', 0x208: 'backPorch', 0x20c: 'videoDimensions', 0x210: 'fbiInit0', 0x214: 'fbiInit1', 0x218: 'fbiInit2', 0x21c: 'fbiInit3',
       0x220: 'hSync', 0x224: 'vSync', 0x228: 'clutData', 0x22c: 'dacData', 0x230: 'maxRgbDelta', 0x300: 'textureMode', 0x304: 'tLOD', 0x308: 'tDetail', 0x30c: 'texBaseAddr', 0x310: 'texBaseAddr1', 0x314: 'texBaseAddr2', 0x318: 'texBaseAddr38', 0x31c: 'trexInit0', 0x320: 'trexInit1'}
REG |= {0x160 + 4 * i: f'fogTable{i}' for i in range(32)} | {0x324 + 4 * i: f'nccTable0_{i}' for i in range(12)} | {0x354 + 4 * i: f'nccTable1_{i}' for i in range(12)}
KIND_MEM, KIND_CFG, KIND_MARK = 0, 1, 2
H = dict(version=1, bytes=2, records=3, init=4, state=5, frames=6, nframes=7, width=8, height=9, first=10, run=11, fbiInit0=12, fbiInit1=13, fbiInit2=14, fbiInit3=15, fbiInit4=16, videoDimensions=17, swaps=18, bufoffset=19, tiles=20)


class Log:
    """a: (n, 2) array of uint32: the records"""
    def __init__(s, a):
        s.a = a; w = a[:, 0]; s.d = a[:, 1]; s.off = w & 0xFFFFFF; s.kind = w >> 28; s.be = (w >> 24) & 15; mem = s.kind == KIND_MEM
        s.isreg = mem & (s.off < 0x400000); s.islfb = mem & (s.off >= 0x400000) & (s.off < 0x800000); s.istex = mem & (s.off >= 0x800000); s.reg = np.where(s.isreg, s.off & 0x3FC, 0xFFFF).astype(np.uint32)
        s.chip = (s.off >> 10) & 15; s.tri = np.flatnonzero((s.reg == 0x80) | (s.reg == 0x100)); s.swap = np.flatnonzero(s.reg == 0x128); s.par = s.isreg & (s.reg >= 8) & (s.reg < 0x100) & (s.reg != 0x80)
    def frame(s, i): return np.searchsorted(s.swap, i, side='left')          # the swap itself belongs to the frame that it ends
    def last(s, r, at, tmu=None):
        """value of register r just before the records at; tmu=0: only writes that reach TMU0 (chip field 0 or bit 1), tmu='fbi': FBI (chip field 0 or bit 0)"""
        w = s.reg == r
        if tmu is not None: w = w & ((s.chip == 0) | ((s.chip >> (1 if tmu == 0 else 0)) & 1 == 1))
        i = np.flatnonzero(w)
        if not len(i): return np.zeros(len(at), np.uint32)
        k = np.searchsorted(i, at) - 1; return np.where(k >= 0, s.d[i[np.maximum(k, 0)]], 0).astype(np.uint32)
    def area(s):
        """area in pixels of every triangle (float vertices of ftriangleCMD; fixed 12.4 for triangleCMD)"""
        f = s.reg[s.tri] == 0x100; V = []
        for k in range(6): a = s.last(0x88 + 4 * k, s.tri).copy().view(np.float32).astype(np.float64); b = (s.last(8 + 4 * k, s.tri).astype(np.int32) << 16 >> 16) / 16.0; V.append(np.where(f, a, b))
        ax, ay, bx, by, cx, cy = V; s.v = V; return np.abs((bx - ax) * (cy - ay) - (cx - ax) * (by - ay)) / 2


def tex_dims(tlod): a = (tlod >> 21) & 3; return (256, 256 >> a) if tlod >> 20 & 1 else (256 >> a, 256)
def tex_level(mode, lod_reg, base, lod):
    """(first byte, bytes) of a mip level in the 4 MB of the TMU, packed layout; None if the level is not resident"""
    w, h = tex_dims(lod_reg); two = 2 if mode >> 11 & 1 else 1; split = lod_reg >> 19 & 1; odd = lod_reg >> 18 & 1
    if split and (lod & 1) != odd: return None
    p = sum(max(w >> l, 1) * max(h >> l, 1) * two for l in range(lod) if not split or (l & 1) == odd); return ((base & 0x7FFFF) * 8 + p) & 0x3FFFFF, max(w >> lod, 1) * max(h >> lod, 1) * two


def load(f):
    """header (dictionary, 'name', 'table': one row per frame: start, count, triangles, register, texture, frame buffer writes, fills, ms) and the records (n, 2)"""
    w = np.fromfile(f, dtype='<u4'); assert w[0] == 0x31544456 and w[1] == 1, 'not a .vdt file'
    h = {k: int(w[i]) for k, i in H.items()}; h['name'] = w[32:48].tobytes().split(b'\0')[0].decode(); n = h['nframes']; h['table'] = w[48:48 + 8 * n].reshape(n, 8); r = w[h['bytes'] // 4:].reshape(-1, 2); assert len(r) == h['records'] == h['init'] + h['state'] + h['frames']; return h, r


CMP = ['never', '<', '==', '<=', '>', '!=', '>=', 'always']; BF = {0: '0', 1: 'As', 2: 'C', 3: 'Ad', 4: '1', 5: '1-As', 6: '1-C', 7: '1-Ad', 15: 'sat/prefog'}
FMT = ['RGB332', 'YIQ422', 'A8', 'I8', 'AI44', 'P8', 'P8/6666', '7', 'ARGB8332', 'AYIQ', 'RGB565', 'ARGB1555', 'ARGB4444', 'AI88', 'AP88', '15']
def text(r, v):
    b = lambda n, c=1: v >> n & ((1 << c) - 1)
    if r == 0x110: return ' '.join(filter(None, ['clip' * b(0), 'chroma' * b(1), 'stipple' * b(2), 'W' * b(3) + ('depth ' + CMP[b(5, 3)] if b(4) else 'no depth test'), ('dither ' + ('2x2' if b(11) else '4x4')) * b(8), 'rgb' * b(9), 'z' * b(10), 'alpha mask' * b(13), ['front', 'back', 'aux', '?'][b(14, 2)], 'bias' * b(16), 'y up' * b(17), 'dither-sub' * b(19)]))
    if r == 0x10c: return (f'alpha test {CMP[b(1, 3)]} {b(24, 8)}' if b(0) else 'no alpha test') + (f'; blend {BF.get(b(8, 4), "?")}, {BF.get(b(12, 4), "?")}' if b(4) else '; no blend')
    if r == 0x108: return 'off' if not b(0) else ' '.join(filter(None, ['on', 'add' * b(1), 'mult' * b(2), 'by alpha' * b(3), 'by z' * b(4), 'constant' * b(5)]))
    if r == 0x300: return f'{FMT[b(8, 4)]} {"persp " * b(0)}min {"bilinear" if b(1) else "point"} mag {"bilinear" if b(2) else "point"}{" clampS" * b(6)}{" clampT" * b(7)}{" trilinear" * b(30)}{" lod-dither" * b(4)} tc {b(12, 9):03x} tca {b(21, 9):03x}'
    if r == 0x304: w, h = tex_dims(v); return f'{w}x{h} lod {b(0, 6) / 4:g}..{b(6, 6) / 4:g} bias {((b(12, 6) ^ 32) - 32) / 4:g}' + ' split' * b(19) + ' multibase' * (b(24) and not b(28, 4))
    if r == 0x104: return f'{"textured" if b(27) else "no texture"} rgb {["iter", "tex", "c1", "lfb"][b(0, 2)]} a {["iter", "tex", "c1", "lfb"][b(2, 2)]} local {["iter", "c0"][b(4)]} cc {b(8, 9):03x} cca {b(17, 9):03x}' + ' subpixel' * b(26) + ' clamp' * b(28)
    return ''


def report(f, nstates=6):
    h, r = load(f); g = Log(r); base = h['init'] + h['state']; print(f"=== {f}\n{h['name']}: {h['width']}x{h['height']}, frames {h['first']}..{h['first'] + h['nframes'] - 1} of {h['run']}; records: init {h['init']}, state {h['state']} (texture words {int(g.istex[h['init']:base].sum())}), frames {h['frames']}")
    print('fbiInit0..4 ' + ' '.join(f"{h[f'fbiInit{k}']:08x}" for k in range(5)) + f"; colour buffers at 0 and {h['bufoffset']:x}h, depth at {2 * h['bufoffset']:x}h, {h['tiles']} tiles of 32 points per row; {h['swaps']} swaps before the window")
    ar = g.area(); k0 = g.tri >= base; T = g.tri[k0]; A = ar[k0]; E = [0, 1, 4, 16, 64, 256, 1024, 4096, 16384, 1e9]
    for k, t in enumerate(h['table']):
        a, z = int(t[0]), int(t[0] + t[1]); q = (T >= a) & (T < z); B = A[q]; c = lambda w: int(np.count_nonzero(w[a:z])); par = c(g.par); cmd = c(np.isin(g.reg, (0x80, 0x100, 0x120, 0x124, 0x128)))
        print(f"-- frame {h['first'] + k}: {int(t[2])} triangles, area {B.sum():.0f} = {B.sum() / (h['width'] * h['height']):.2f} screens, median {np.median(B) if len(B) else 0:.1f}; writes: {par} triangle parameters, {cmd} commands, {int(t[3]) - par - cmd} state, {int(t[4])} texture words = {4 * int(t[4])} bytes, {int(t[5])} frame buffer; {int(t[6])} fills; {int(t[7])} ms in the emulator")
        n, _ = np.histogram(B, E); s, _ = np.histogram(B, E, weights=B); print('   area   ' + ' '.join(f'{("<" + str(int(e))) if e < 1e9 else ">=16384":>8s}' for e in E[1:]) + '\n   number ' + ' '.join(f'{x:8d}' for x in n) + '\n   pixels ' + ' '.join(f'{x:8.0f}' for x in s))
    for reg in (0x110, 0x10c, 0x108, 0x104, 0x300, 0x304):
        v = g.last(reg, T, 0 if reg >= 0x300 else 'fbi'); u, inv = np.unique(v, return_inverse=True); n = np.bincount(inv); s = np.bincount(inv, weights=A); o = np.argsort(-s); print(f'{REG[reg]}: {len(u)} values')
        for j in o[:nstates]: print(f'   {int(u[j]):08x} {100 * n[j] / len(T):5.1f} % of triangles {100 * s[j] / A.sum():5.1f} % of pixels  {text(reg, int(u[j]))}')


if __name__ == '__main__':
    a = sys.argv[1:]; n = 6
    if '--states' in a: i = a.index('--states'); n = int(a[i + 1]); del a[i:i + 2]
    if not a: print(__doc__)
    for f in a: report(f, n)
