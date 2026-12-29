#!/usr/bin/env python3
"""
test_measure.py: what the board says about its speed, measured on the circuit itself: soc/ku5p_pc_top.sv as it is built, with a model of the test port (BSCANE2), empty modules instead of the PC, the HDMI
output, the network, the 3D card and the memory (their headers are read from the sources), and the real tools/ku5_jtag_probe.py at the other end of the cable. sim/tb_measure.cpp drives the counters and the
pictures and counts for itself: every event, and pictures compared dot by dot.   [seed]
"""
import contextlib, io, json, os, random, re, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE); sys.path[:0] = [ROOT + '/tools', ROOT + '/tools/lab/board']; sys.dont_write_bytecode = True
import ku5_jtag_probe as J
import pmu
SEED = int(sys.argv[1]) if len(sys.argv) > 1 else 1; RATE = 2_000_000; OBJ = HERE + '/obj_measure'; bad = []          # (the clock of the PC is said to be 2 MHz: a second is short)

# the test port: the states of IEEE 1149.1, instruction register with 6 bits; the four signals are true while the port is in the state, as on the chip
TAP = """module BSCANE2 #(parameter JTAG_CHAIN = 1) (output logic CAPTURE, DRCK, RESET, RUNTEST, SEL, SHIFT, TCK, TDI, TMS, UPDATE, input logic TDO);
  logic b_tck /*verilator public_flat_rw*/ = 1'b0, b_tms /*verilator public_flat_rw*/ = 1'b1, b_tdi /*verilator public_flat_rw*/ = 1'b0;
  typedef enum logic [3:0] { TLR, RTI, SDR, CDR, HDR, E1D, PDR, E2D, UDR, SIR, CIR, HIR, E1I, PIR, E2I, UIR } st_t;
  st_t st = RTI; logic [5:0] ir = 6'h09, sh = 6'd0;
  always_ff @(posedge b_tck) begin
    case (st)
      TLR: st <= b_tms ? TLR : RTI;  RTI: st <= b_tms ? SDR : RTI;
      SDR: st <= b_tms ? SIR : CDR;  CDR: st <= b_tms ? E1D : HDR;  HDR: st <= b_tms ? E1D : HDR;  E1D: st <= b_tms ? UDR : PDR;  PDR: st <= b_tms ? E2D : PDR;  E2D: st <= b_tms ? UDR : HDR;  UDR: st <= b_tms ? SDR : RTI;
      SIR: st <= b_tms ? TLR : CIR;  CIR: st <= b_tms ? E1I : HIR;  HIR: st <= b_tms ? E1I : HIR;  E1I: st <= b_tms ? UIR : PIR;  PIR: st <= b_tms ? E2I : PIR;  E2I: st <= b_tms ? UIR : HIR;  UIR: st <= b_tms ? SDR : RTI;
    endcase
    if (st == HIR) sh <= {b_tdi, sh[5:1]};
    if (st == UIR) ir <= sh;
    if (st == TLR) ir <= 6'h09;
  end
  assign {CAPTURE, SHIFT, UPDATE, RESET, RUNTEST} = {st == CDR, st == HDR, st == UDR, st == TLR, st == RTI};
  assign SEL = ir == 6'h23; assign TCK = b_tck; assign TDI = b_tdi; assign TMS = b_tms; assign DRCK = b_tck && SEL && (st == CDR || st == HDR);
endmodule
"""
EV = ['l1d_miss_cyc', 'hum_hit', 'l2_miss_cyc', 'tlb_walk_busy', 'uc_hit_cyc', 'flush_cyc']
PC = '  logic b_ce /*verilator public_flat_rw*/, b_de /*verilator public_flat_rw*/, b_vs /*verilator public_flat_rw*/, b_il /*verilator public_flat_rw*/, b_fi /*verilator public_flat_rw*/;\n' \
     '  logic [23:0] b_rgb /*verilator public_flat_rw*/; logic [2:0] b_ret /*verilator public_flat_rw*/; logic [12:0] b_ev /*verilator public_flat_rw*/;\n' \
     '  assign {vid_ce, vid_de, vid_vs, vid_ilace, vid_field, vid_rgb, dbg_ret_insn_v} = {b_ce, b_de, b_vs, b_il, b_fi, b_rgb, b_ret};\n' \
     '  assign {pmu_flush_vec, ' + ', '.join('pmu_' + e for e in EV[::-1]) + '} = b_ev;\n'
# file, module, what the empty module does: the card is the disk (so the PC starts at once); the size of the picture in the words of the scaler
STUB = [('soc/pc_soc_top.sv', 'pc_soc_top', PC), ('soc/pc_hdmi_av.sv', 'pc_hdmi_av', "  assign scaler_info = {11'd640, 10'd480, 2'd1, 9'd120, 11'd640, 10'd480, 11'd320};\n"), ('soc/net/ku5_link.sv', 'ku5_link', "  assign up = 1'b1;\n"),
        ('soc/voodoo/voodoo_card.sv', 'voodoo_card', ''), ('soc/net/rgmii_phy_ku5p.sv', 'rgmii_phy_ku5p', ''), ('soc/pcf8563_rtc_bridge.sv', 'pcf8563_rtc_bridge', ''), ('soc/ku5p_ddr4_bridge.sv', 'ku5p_ddr4_bridge', ''), ('soc/vid_mem_port.sv', 'vid_mem_port', '')]
SEE = ('soc_rst', 'held', 'snap_busy', 'jtag_ctrl_q', 'bscan_sr_q', 'bscan_cap', 'bscan_sel', 'vid_vs_total_q', 'vid_uniq_total_q')


def check(ok, *what):
    if not ok: bad.append(what); print('WRONG', *what)


def build():
    os.makedirs(OBJ, exist_ok=True); p = open(HERE + '/top_prims.sv').read(); q = re.sub(r'^module BSCANE2 .*?endmodule\n', lambda m: TAP, p, flags=re.M | re.S); assert q != p; t = [q]
    for f, m, body in STUB: t.append(re.search(rf'^module {m} .*?^\);\n', open(f'{ROOT}/{f}').read(), re.M | re.S)[0] + body + 'endmodule\n')
    open(OBJ + '/around.sv', 'w').write('\n'.join(t)); open(OBJ + '/see.vlt', 'w').write('`verilator_config\n' + ''.join(f'public_flat_rd -module "ku5p_pc_top" -var "{v}"\n' for v in SEE))
    r = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', '2', '-O3', '--x-assign', 'fast', '--x-initial', 'fast', '-CFLAGS', '-O2', '-Wno-fatal', '-Wno-lint', '-Wno-MULTIDRIVEN', '-DSIMULATION', '--no-timing', '--timescale-override', '1ns/1ps', '--pins-inout-enables', f'-GSOC_CLK_RATE={RATE}',
                        '--top-module', 'ku5p_pc_top', '-Mdir', OBJ, '-o', 'tb', OBJ + '/see.vlt', OBJ + '/around.sv', ROOT + '/soc/konst.sv', ROOT + '/soc/ku5p_pc_top.sv', HERE + '/tb_measure.cpp'], cwd=ROOT, capture_output=True, text=True)
    if r.returncode: sys.exit('the bench could not be built:\n' + '\n'.join(l for l in (r.stdout + r.stderr).split('\n') if 'rror' in l)[:3000])


class Bench:
    """the program; one line of an order, one line of an answer"""
    def __init__(s):
        s.p = subprocess.Popen([OBJ + '/tb'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True); s.line()
    def line(s):
        l = s.p.stdout.readline()
        if not l or l[0] == '?': sys.exit(f'the bench stopped: {l}')
        return l.strip()
    def tell(s, *a): s.p.stdin.write(' '.join(map(str, a)) + '\n')
    def ask(s, *a): s.tell(*a); s.p.stdin.flush(); return s.line()
    def end(s): s.p.stdin.close(); s.p.wait()
    def run(s, n): return int(s.ask('R', int(n)))
    def events(s, rnd, p=None): s.ask('E', *(p or [int(65536 * rnd.random() ** 3) for _ in range(16)]), rnd.getrandbits(40))
    def tck(s, mhz): s.ask('C', int(500_000 / mhz))
    def picture(s, w, h, ht=None, vt=None, back=0, seed=0, rep=1, ilace=0, ce=0, x=0, y=0, bw=0, bh=0, col=0, kind=0): s.tell('P', w, h, ht or w + 12, vt or h + 5, back, seed, rep, ilace, ce, x, y, bw, bh, col, kind)
    def counts(s): return tuple(map(int, s.ask('W').split()))


class Cable(J.FtdiJtag):
    """the adapter of the probe: its commands go to the bench instead of the USB port"""
    B = None
    def __init__(s, *a): s.ctx = s.pid = 1; s.buf = b''; s.words = []
    def close(s): pass
    def _write(s, b): s.buf += bytes.fromhex(s.B.ask('J', b.hex()))
    def _read_exact(s, n, timeout=1.0): r, s.buf = s.buf[:n], s.buf[n:]; assert len(r) == n; return r
    def bank(s, word): r = s.shift_dr(word, 256); return [r >> 32 * i & 0xFFFFFFFF for i in range(8)]


NAMES = ['ins', 'l1d_miss', 'hum_hit', 'l2_miss', 'tlb_walk', 'uc_hit', 'flush', 'cond', 'ret', 'ind', 'rep', 'mmu', 'viol', 'sys']


def words(b0, b4, b5, b6): return {'ins': b0[4], 'uniq_tot': b4[5], 'vs_tot': b4[6] & 0x3FFFF, **dict(zip(('cyc', *NAMES[1:7]), b5)), **dict(zip(NAMES[7:], b6))}


def one_instant(b, x, what):
    """the 17 counters of a reading against the reference after so many clocks -> how many clocks ago that was"""
    l = b.ask('H', x['cyc']).split()
    if l == ['none']: check(False, what, f'the clocks of the sample, {x["cyc"]}, are not among the last 2^18'); return None
    r = list(map(int, l)); d = {k: (x[k], v) for k, v in zip(NAMES, r) if x[k] != v}; check(not d, what, 'not one instant: after the clocks in bank 5 the others are (read, right)', dict(list(d.items())[:4]))
    check(r[14] <= x['vs_tot'] <= r[15] and r[16] <= x['uniq_tot'] <= r[17], what, 'the pictures of another instant', x['vs_tot'], x['uniq_tot'], r[14:18]); return r[18]


def samples(b):
    """One sample: all 17 counters of the same clock, whatever the test clock, the pauses and the moment; its number; it stands still for at least a period of the test clock before it is read. And a program
    from before, that knows nothing of it, gets a new sample with every bank that it chooses"""
    rnd = random.Random(SEED); c = Cable(); b.ask('A', 32, 16, 40, 20, 3); last = None; age = 0; old = 0
    for i in range(400):
        if i % 20 == 0: b.events(rnd)
        b.tck(rnd.choice((0.7, 3, 6, 6, 15, 30, 45))); b.run(rnd.choice((0, 1, 7, 300, 5000))); t = b.run(0); B = c.read_fps_pmu_snapshot(); x = words(*B); n = one_instant(b, x, f'sample {i}'); m = J.sample_of(*B)
        if n is None: break
        check(isinstance(m, int) and (last is None or m == (last + 2) % 64), f'sample {i}: its number', m, 'after', last); last = m if isinstance(m, int) else None          # (the last control word takes one more)
        age = max(age, n); check(b.run(0) - n >= t, f'sample {i} is older than the question', n)
        if bad: return
    q, k, p = map(int, b.ask('V').split()); check(k >= 1600, 'captures seen by the bench', k); check(q >= 10_000, f'a sample was read {q / 1000:.1f} ns after it had changed')
    for i in range(60):                                                  # a program from before: chooses the banks without bit 7
        b.tck(rnd.choice((3, 6, 30))); c.reset_to_idle(); c.shift_ir(J.IR_USER4); t = b.run(0); R = {}
        for bank, nxt in ((0, 4), (4, 5), (5, 6), (6, 0)):
            R[bank] = c.bank(0xA55A0000 | nxt << 4); e = b.run(0)
            if bank == 5: n = int(b.ask('H', R[5][0]).split()[18]); old = max(old, n); check(e - n >= t - 200, 'an old program: bank 5 is older than the word that chose it', e - n, t)          # (t: some test clocks after the word)
            t = e; b.run(rnd.choice((0, 2000)))
        x = words(R[0], R[4], R[5], R[6]); r = list(map(int, b.ask('H', x['cyc']).split())); check(x['ins'] <= r[0] and all(x[k] >= v for k, v in zip(NAMES[7:], r[7:14])), 'an old program: bank 0 is from before bank 5, bank 6 from after it', x)
        check([w >> 16 for w in (R[0][7], R[4][7], R[5][7], R[6][7])] == [0x55AA, 0x55A4, 0x55A5, 0x55A6] and R[5][7] & 0xFFFF == RATE // 100_000 and R[4][3:5] == [640 << 21 | 480 << 11 | 320, 640 << 21 | 480 << 11 | 1 << 9 | 120], 'marks, clock and size of the picture', R)
    print(f'  460 readings, a sample had stood still for at least {q / 1000:.0f} ns, was at most {age} clocks old')


def quick(b):
    """asks one after the other without a pause (test logic resets, control words), the PC reset in between or held in it: a sample is of one instant all the same, and never of another life of the PC"""
    rnd = random.Random(SEED + 1); c = Cable(); b.ask('A', 32, 16, 40, 20, 2); zero = lives = soon = 0; cyc = 0
    for i in range(300):
        if i % 10 == 0: b.events(rnd)
        b.tck(rnd.choice((6, 30, 60)))
        for _ in range(rnd.randrange(6)): c.reset_to_idle() if rnd.random() < 0.6 else (c.shift_ir(J.IR_USER4), c.shift_dr(0xA55A0000 | rnd.choice((0, 0x10, 0x40, 0x50, 0x80, 0xE0)), 256))
        r = rnd.random()
        if r < 0.3: c.reset_to_idle(); c.shift_ir(J.IR_USER4); c.shift_dr(0xA55A0001, 256); b.run(rnd.choice((1, 40, 300))); c.shift_dr(0xA55A0001 if r < 0.1 else 0xA55A0000, 256); b.run(rnd.choice((0, 100, 135, 2000)))
        for k in range(2):
            B = c.read_fps_pmu_snapshot() if r >= 0.1 else held(c, 20 * k); m = J.sample_of(*B); soon += m == J.LATE
            if m != J.LATE: break
        x = words(*B); check(isinstance(m, int), f'quick {i}: number of the sample', m); one_instant(b, x, f'quick {i}'); zero += x['cyc'] == 0; lives += x['cyc'] < cyc; cyc = x['cyc']
        if x['cyc'] == 0: check(not any(x.values()), f'quick {i}: the PC is in reset, but', x)
        if len(bad) > 3: return
    check(zero >= 10 and lives >= 40, 'too few resets for this test', zero, lives); check(0 < soon < 30, 'with a test clock of 60 MHz the bank can come before the sample, and then it has to say so', soon); q, k, p = map(int, b.ask('V').split()); check(q >= 6000, f'a sample was read {q / 1000:.1f} ns after it had changed'); c.reset_to_idle(); b.run(1000)
    print(f'  300 readings, {lives} other lives of the PC, {zero} times in its reset, {soon} times too soon for the sample')


def held(c, wait):
    """the banks while the control word keeps the PC in reset (a test logic reset would let it go: the words choose the banks and keep bit 0)"""
    c.shift_dr(0xA55A0001, 256); c.B.run(wait); return [c.bank(0xA55A0081 | n << 4) for n in (4, 5, 6)] + [c.bank(0xA55A0001)]


def stopped(b):
    """the clock of the PC stands still: no sample, and the probe says so instead of showing the last one"""
    c = Cable(); b.tck(6); b.ask('A', 32, 16, 40, 20, 2); b.run(5000); c.read_fps_pmu_snapshot(); b.ask('X', 0)
    for i in range(5):
        m = J.sample_of(*c.read_fps_pmu_snapshot()); check(m == J.LATE, 'the clock of the PC stands still, the probe says', m)
    b.ask('X', 1); b.run(100); B = c.read_fps_pmu_snapshot(); check(isinstance(J.sample_of(*B), int), 'the clock runs again', J.sample_of(*B)); one_instant(b, words(*B), 'after the clock has stood still')


class Time:
    """the clock of the computer is that of the bench"""
    CLOCK_MONOTONIC = 6
    def __init__(s, b): s.b = b
    def clock_gettime(s, n): return s.b.run(0) / RATE
    def time(s): return s.clock_gettime(0)
    monotonic = time
    def sleep(s, x): s.b.run(x * RATE)


def program(b):
    """the whole program: --fps, --pmu, --mode, --dump against the reference"""
    rnd = random.Random(SEED + 2); b.tck(6); J.time = Time(b); J.FtdiJtag = Cable; b.events(rnd, [40000, 30000, 20000, 1000, 80, 400, 800, 41000, 500, 130, 13, 33, 7, 26, 5, 20])
    b.ask('A', 100, 100, 160, 125, 2)                                    # (20000 clocks a picture: 100 a second, 50 of them new)
    def say(*a):
        sys.argv = ['probe', *map(str, a)]; o = io.StringIO()
        with contextlib.redirect_stdout(o): J.main()
        return o.getvalue()
    b.run(3 * RATE); o = say('--fps', 3); j = json.loads(o.rstrip('\n').split('\n')[-1][9:]); r = pmu.read(o); e = 90000 / 65536
    check(j['valid'] and j['snapshot'] and r['valid'], '--fps: not valid', j['reason']); check(abs(r['ipc'] - e) < 0.003 and abs(r['mips'] - 2 * e) < 0.01, '--fps: IPC, MIPS', r['ipc'], r['mips'], 'for', e, 2 * e)
    check(abs(r['fps'] - 50) < 0.5 and abs(r['vs'] - 100) < 0.7 and not r['fps_least'], '--fps: pictures a second', r['fps'], r['vs'], 'for 50 and 100'); n = j['counters']; check(n['uniq_tot'] * 2 - 2 <= n['vs_tot'] <= n['uniq_tot'] * 2 + 2, '--fps: pictures', n)
    check(re.search(r'\[t\+03s\] src=640x480 -> HDMI=640x480@1x\(320,120\) 1s_uniq=(49|50|51)fps 1s_vs=(99|100|101)Hz', o), '--fps: the counters of the last second', o[:400]); x = say('--mode'); check(x.endswith('640 480\n'), '--mode', x)
    o = say('--pmu', 2); r = pmu.read(o); check(r['valid'] and abs(r['ipc'] - e) < 0.003 and abs(r['uc'] - 100 * 41000 / 65536) < 0.2, '--pmu', r); o = say('--dump'); check('magic=0x55AA OK' in o and 's3_seen_nz=1' in o, '--dump', o)



def pictures(b):
    """Every kind of change is counted once and a picture that stands still never, in all modes, with every rhythm of the dots; the reference compares the dots"""
    b.ask('A', 8, 8, 8, 8, 0); c = Cable(); b.tck(6); T = {}
    def reset(): c.reset_to_idle(); c.shift_ir(J.IR_USER4); c.shift_dr(0xA55A0001, 256); b.run(300); c.shift_dr(0xA55A0000, 256); b.run(400)
    def group(name, L, new, vs=None):
        """these pictures; new: how many of them differ from the one before (known beforehand, to check the reference, too)"""
        a = b.counts()
        for p in L: b.picture(**p)
        z = b.counts(); d = [y - x for x, y in zip(a, z)]; T.setdefault(name, []).append((d[1], new)); check(d[3] == new, f'{name}: the test itself: {new} changes were meant, the dots changed {d[3]} times'); check(d[1] == new, f'{name}: {d[1]} of {new} changes counted'); check(d[0] == d[2] == (vs or len(L)), f'{name}: vertical syncs', d[0], d[2], vs or len(L))
    M = [('640x480', dict(w=640, h=480, ht=800, vt=525)), ('800x600, gaps', dict(w=800, h=600, ht=840, vt=606, ce=1)), ('640x400 doubled rows', dict(w=640, h=400, ht=800, vt=449, rep=2)), ('720x400', dict(w=720, h=400, ht=900, vt=449)), ('1024x768', dict(w=1024, h=768, ht=1040, vt=774)), ('320x200, random gaps', dict(w=320, h=200, ht=400, vt=225, ce=2)),
         ('641x480', dict(w=641, h=480, ht=660, vt=486)), ('1024x768 interlaced', dict(w=1024, h=768, ht=1040, vt=390, ilace=1))]
    for i, (n, m) in enumerate(M):
        f = 1 + m.get('ilace', 0)
        # the counterexamples of the review: a full picture in five colours, a white block of 16 dots that goes down, right and by 32 dots
        b.picture(**m, seed=0x123456); group(n + ', full colours', [dict(m, seed=x) for x in (0xFFFFFF, 0xFF0000, 0x00FF00, 0x0000FF, 0, 0)], 5, 6 * f)
        k = dict(m, bw=16, bh=16, col=0xFFFFFF); group(n + ', block goes down', [dict(k, x=128, y=60 + j) for j in range(4)], 4, 4 * f); group(n + ', block goes right', [dict(k, x=128 + j, y=63) for j in (1, 2, 34, 34)], 3, 4 * f)
    for i in range(12):                                                  # small pictures, many of them: backgrounds, sprites, scrolling up and down, one dot, one bit
        rnd = random.Random(SEED * 100 + i); w = rnd.choice((32, 64, 64, 96, 160, 33, 90, 8, 1)); h = rnd.choice((48, 64, 7, 2, 1)); m = dict(w=w, h=h, ht=w + rnd.choice((1, 8, 40)), vt=h + rnd.choice((4, 9)), ce=i % 3, back=rnd.choice((0, 0, 1, 2, 3)), seed=rnd.getrandbits(24)); n = f'small {i}: {w}x{h}, background {m["back"]}'
        S = lambda **k: dict(m, **k); b.picture(**S()); group(n + ' still', [S()] * 20, 0)
        D = set()
        while len(D) < min(12, w * h // 2): D.add((rnd.randrange(w), rnd.randrange(h)))
        L = []
        for x, y in D: L += [S(x=x, y=y, bw=1, bh=1, col=raw(m, x, y) ^ 1 << rnd.randrange(24)), S()]
        group(n + ' one bit of one dot', L, len(L))
        if h > 20 and w > 20: k = dict(bw=9, bh=7, kind=1, col=rnd.getrandbits(24) | 0x80); L = [S(x=5, y=j % 30, **k) for j in range(60)]; group(n + ' a figure goes down', L, 60); L = [S(x=j % 9 + 1, y=9, **k) for j in range(18)]; group(n + ' a figure goes right', L, 18)
    m = dict(w=320, h=64, ht=330, vt=68, back=3); L = [dict(m, seed=4096 * j) for j in range(1, 40)]; b.picture(**m); group('text that scrolls up', L, 39); group('text that scrolls down', L[-2::-1], 38)
    E = dict(w=0, h=0, ht=40, vt=30); e = dict(w=64, h=0, ht=70, vt=20); z = dict(w=0, h=30, ht=40, vt=40); black = dict(w=64, h=40, ht=70, vt=50); b.picture(**E); group('no dots', [E, e, z, E], 0); group('black for no dots, and back', [black, black, E, E, black], 3); group('black, one row more', [dict(black, h=41), dict(black, h=41), black], 2)
    il = dict(w=64, h=64, ht=70, vt=40, ilace=1, back=2); b.picture(**il); b.counts(); group('interlaced, still', [il] * 9, 0, 18); group('interlaced, every picture a new one', [dict(il, seed=j) for j in range(1, 10)], 9, 18); group('interlaced, one dot of the second field', [dict(il, x=5, y=33, bw=1, bh=1, col=0x010203), il], 2, 4)
    reset(); b.picture(**black); b.picture(**black); a = b.counts(); check(a == (2, 1, 2, 1), 'after a reset of the PC: pictures, new ones', a); check(not c.read_fps_pmu_snapshot()[0][0] >> 11 & 1, 'black pictures: a dot that is not black was seen'); b.picture(**dict(black, x=3, y=3, bw=1, bh=1, col=0x000100)); b.counts(); check(c.read_fps_pmu_snapshot()[0][0] >> 11 & 1, 'a green dot was not seen')
    x = [v for l in T.values() for v in l]; print(f'  {sum(n for d, n in x)} changes in {len(x)} groups, {sum(d for d, n in x)} counted')


def raw(m, x, y):
    """the dot of the background as sim/tb_measure.cpp makes it"""
    if m['back'] == 0: return m['seed']
    if m['back'] == 1: return (x // 32 * 0x101028 + y // 32 * 0x503004) & 0xFCFCFC
    z = (x + 4096 * y + m['seed']) * 2654435761 & 0xFFFFFFFF; z ^= z >> 15; z = z * 2246822519 & 0xFFFFFFFF; z ^= z >> 13; return z & 0xFFFFFF if m['back'] == 2 else 0xA8A8A8 if (z >> 9 & 7) < 2 else 0


if __name__ == '__main__':
    build()
    for f in (samples, quick, stopped, program, pictures):
        n = len(bad); t = time.time(); J.time = time; b = Cable.B = Bench(); f(b); b.end(); print(f'{"ok   " if len(bad) == n else "WRONG"} {f.__name__} ({time.time() - t:.0f} s)', flush=True)
    print(f'measure: {len(bad)} WRONG' if bad else 'measure: PASS (one sample of all counters, every change of the picture)'); sys.exit(bool(bad))
