#!/usr/bin/env python3
"""test_pins.py: s34c to s34h had the registers at the pins of the microSD slot in the I/O blocks of an HD bank: these need 8 ns a period, their clock has 4 ns. Vivado says it only in the pulse width column of the timing summary,
and nobody looked there. Checked here: no register in soc/ asks for an I/O block (IOB = "TRUE"; the network has its own IDDRE1 and ODDRE1), and timing(), which the release script uses, refuses a report with any kind of violation.
The same for the pointers between two clocks: skew() reads report_bus_skew, bits() the list of fpga/ptr_bits.tcl (every single bit under a constraint); constraints() counts them in atk_ku5_pc.xdc"""
import glob, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def timing(text):
    """the numbers of a report_timing_summary: {wns, whs, wpws, total}, or ValueError with what is violated"""
    i = text.find('Design Timing Summary'); n = next((l.split() for l in text[i:].split('\n') if re.match(r'(\s*-?\d+\.\d+\s+-?\d+\.\d+\s+\d+\s+\d+){3}', l)), None) if i >= 0 else None
    if not n: raise ValueError('no timing summary in this report')
    r = {'wns': float(n[0]), 'whs': float(n[4]), 'wpws': float(n[8]), 'total': int(n[3])}; bad = [f'{w} {v} ({k} end points)' for w, v, k in (('setup', n[0], n[2]), ('hold', n[4], n[6]), ('pulse width', n[8], n[10])) if float(v) < 0 or int(k)]
    if 'All user specified timing constraints are met' not in text: bad.append('Vivado says: constraints are not met')
    if bad: raise ValueError('; '.join(bad))
    return r


def constraints(xdc): return len(re.findall(r'^set_bus_skew\s', xdc, re.M))


def skew(text, n):
    """report_bus_skew with our n constraints (and 4 of Vivado for its own dbg_hub): the smallest slack, or ValueError. (Vivado does not count a violation here in the timing summary)"""
    h = text.rsplit('1. Bus Skew Report Summary', 1); h = h[1].split('2. Bus Skew Report Per Constraint', 1)[0] if len(h) == 2 else ''; T = re.findall(r'^(\d+)\s+\d+\s+(\[.*)$', h, re.M); I = [int(x) for x, _ in T]; own = sum('dbg_hub/' not in x for _, x in T); V = [tuple(map(float, x)) for x in re.findall(r'^\s*(?:Slow|Fast)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s*$', h, re.M)]
    if own != n or I != list(range(1, len(I) + 1)) or len(V) != len(I): raise ValueError(f'bus skew: {own} of our {n} constraints are in the report, {len(V)} numbers for {len(I)} rows')
    bad = [i for i, (lim, act, sl) in zip(I, V) if sl < 0 or abs(lim - act - sl) > 0.002]
    if bad: raise ValueError(f'bus skew violated: constraint {bad}')
    return min(v[2] for v in V)


# the first registers behind another clock: bits and limit (ns) of every pointer. A queue that becomes deeper, or a new one, has to be entered here
POINTERS = {'u_ddr4_bridge/wf_wptr_g_s1_ui_reg': (3, 2), 'u_ddr4_bridge/wf_rptr_g_s1_soc_reg': (3, 2), 'u_ddr4_bridge/rf_req_wptr_g_s1_ui_reg': (3, 2), 'u_ddr4_bridge/rf_req_rptr_g_s1_soc_reg': (3, 2), 'u_ddr4_bridge/rf_resp_wptr_g_s1_soc_reg': (3, 2), 'u_ddr4_bridge/rf_resp_rptr_g_s1_ui_reg': (3, 2), 'u_vid_mem/u_wq/wg1_reg': (5, 5), 'u_vid_mem/u_wq/rg1_reg': (5, 3), 'u_vid_mem/u_rq/wg1_reg': (5, 5), 'u_vid_mem/u_rq/rg1_reg': (5, 3), 'u_vid_mem/u_ds/wg1_reg': (5, 3), 'u_vid_mem/u_ds/rg1_reg': (5, 5), 'u_link/u_net/u_rq/wg1_reg': (5, 7), 'u_link/u_net/u_rq/rg1_reg': (5, 3), 'u_link/u_net/u_tq/wg1_reg': (4, 3), 'u_link/u_net/u_tq/rg1_reg': (4, 7), 'u_link/u_con/wg1_reg': (7, 3), 'u_link/u_con/rg1_reg': (7, 7), 'u_voodoo/u_hq/wg1_reg': (6, 5), 'u_voodoo/u_hq/rg1_reg': (6, 7), 'u_voodoo/u_ans/wg1_reg': (3, 7), 'u_voodoo/u_ans/rg1_reg': (3, 5), 'u_voodoo/u_vq/wg1_reg': (5, 7), 'u_voodoo/u_vq/rg1_reg': (5, 5), 'u_voodoo/u_mem/u_cq/wg1_reg': (5, 7), 'u_voodoo/u_mem/u_cq/rg1_reg': (5, 3), 'u_voodoo/u_mem/u_aq/wg1_reg': (5, 3), 'u_voodoo/u_mem/u_aq/rg1_reg': (5, 7)}


def bits(text, n, want=POINTERS):
    """the list of ptr_bits.tcl: the number of bits, or ValueError"""
    L = [l for l in text.split('\n') if l]; m = re.fullmatch(r'POINTERS (\d+) constraints, (\d+) bits, (\d+) wrong', L[-1]) if L else None
    if not m: raise ValueError('pointer bits: the list is not complete')
    bad = [l for l in L[:-1] if not l.startswith('COVERED ')]; k = len(L) - 1 - len(bad)
    if bad or int(m[3]): raise ValueError(f'pointer bits without a constraint: {"; ".join(bad)[:300]}')
    if int(m[1]) != n or int(m[2]) != k: raise ValueError(f'pointer bits: {m[1]} constraints ({n} in the XDC), {k} bits listed of {m[2]}')
    G = {}
    for l in L[:-1]: i, lim, r, b = re.fullmatch(r'COVERED (\d+) ([\d.]+) (\S+)\[(\d+)\] <- \S+', l).groups(); G.setdefault((int(i), r, float(lim)), []).append(int(b))
    if sorted(i for i, _, _ in G) != list(range(1, n + 1)): raise ValueError(f'pointer bits: constraints {sorted(i for i, _, _ in G)} are listed, not 1 to {n}')
    bad = [f'{r}: bits {sorted(b)}, {lim} ns, not {w}' for (i, r, lim), b in G.items() for w in [want.get(r)] if w is None or sorted(b) != list(range(w[0])) or lim != w[1]]
    if bad or len(G) != len(want): raise ValueError(f'pointer bits: {"; ".join(bad)[:300]} ({len(G)} pointers of {len(want)})')
    return k


def clock(text):
    """the clock of the PC in MHz, from the clock table of the timing report"""
    m = re.findall(r'^\s*clk_soc_raw\s+\{[^}]*\}\s+([\d.]+)\s+([\d.]+)\s*$', text, re.M)
    if len(m) != 1 or abs(float(m[0][0]) * float(m[0][1]) / 1000 - 1) > 0.001: raise ValueError(f'no clear clock clk_soc_raw in the timing report: {m}')
    return 1000 / float(m[0][0])


def sheet(text, mhz, sums):
    """design.txt (fpga/soc_clock.tcl): divider, number of the rate and timing report agree, and every file is the one that was written from this design. sums: {file: SHA-256}"""
    L = text.split(); d = re.fullmatch(r'DIVIDER ([\d.]+) RATE (\d+) (.*)END', ' '.join(L))
    if not d: raise ValueError('design.txt is missing or not complete')
    f = 1500e6 / float(d[1]); S = {n: h for h, n in re.findall(r'SHA256 ([0-9a-f]{64}) (\S+)', d[3])}
    if abs(int(d[2]) - f) > 0.5 or abs(mhz * 1e6 / f - 1) > 0.0005: raise ValueError(f'the clocks do not agree: divider {d[1]} = {f / 1e6:.3f} MHz, the design counts with {int(d[2]) / 1e6:.3f}, the timing report has {mhz:.3f}')
    if S != sums: raise ValueError(f'not from one design: {sorted(n for n in S.keys() | sums.keys() if S.get(n) != sums.get(n))}')


# What has no limit, section by section of check_timing, and may be so: the JTAG primitive; keys, lamps, fan, clock chip, PS/2 and serial line are slow or sampled twice; the network has its own delay elements and the
# picture its serialisers, their times come from the board (both without a limit since the first version)
FREE = {'no_clock': 'u_bscan4/INTERNAL_TCK', 'unconstrained_internal_endpoints': 'u_bscan4/TDO', 'no_input_delay': 'eth_rx_ctl eth_rxd[0] eth_rxd[1] eth_rxd[2] eth_rxd[3] iic_sda key[0] key[1] ps2_bus[0] ps2_bus[1] ps2_bus[2] ps2_bus[3] sys_rst_n sd_cd_n',
        'no_output_delay': 'c0_ddr4_reset_n eth_rst_n eth_tx_ctl eth_txc eth_txd[0] eth_txd[1] eth_txd[2] eth_txd[3] fan_pwm iic_scl iic_sda led[0] led[1] ps2_bus[0] ps2_bus[1] ps2_bus[2] ps2_bus[3] tmds_clk_p tmds_data_p[0] tmds_data_p[1] tmds_data_p[2] uart_txd sd_clk'}


def free(text, want=FREE):
    """check_timing -verbose: the number of ends without a limit, or ValueError when they are not exactly those of FREE"""
    S = re.split(r'^\d+\. checking (\w+) \((\d+)\)\n-+\n', text, flags=re.M)[1:]; got = {n: (int(k), {l.strip() for l in b.split('\n') if l.strip() and not l.startswith(' ')}) for n, k, b in zip(S[::3], S[1::3], S[2::3])}
    if len(got) != 12: raise ValueError(f'check_timing: {len(got)} of 12 sections in the report')
    for n, (k, L) in got.items():
        w = set(want.get(n, '').split())
        if L != w or k != len(w): raise ValueError(f'check_timing, {n}: new {sorted(L - w)[:6]}, not there any more {sorted(w - L)[:6]}, {k} in all')
    return sum(k for k, _ in got.values())


HEAD = '| Design Timing Summary\n    WNS(ns)      TNS(ns)  TNS Failing Endpoints  TNS Total Endpoints      WHS(ns)      THS(ns)  THS Failing Endpoints  THS Total Endpoints     WPWS(ns)     TPWS(ns)  TPWS Failing Endpoints  TPWS Total Endpoints\n    -------      -------\n'
MET = '\n\nAll user specified timing constraints are met.\n'; NOT = '\n\nTiming constraints are not met.\n'
GOOD = '      0.000        0.000                      0               335507        0.001        0.000                      0               334909        0.000        0.000                       0                100546'
CASES = [(GOOD, MET, None), ('      0.014        0.000                      0               335061        0.006        0.000                      0               334463       -4.000      -28.000                       7                100206', NOT, 'pulse width -4.000 (7'),
         ('     -0.003       -0.005                      2               335507        0.001        0.000                      0               334909        0.000        0.000                       0                100546', NOT, 'setup -0.003 (2'),
         ('      0.014        0.000                      0               335061       -0.006       -0.010                      3               334463        0.000        0.000                       0                100206', NOT, 'hold -0.006 (3'), (GOOD, NOT, 'not met')]

if __name__ == '__main__':
    F = sorted(set(glob.glob(ROOT + '/soc/*.sv') + glob.glob(ROOT + '/soc/net/*.sv') + glob.glob(ROOT + '/soc/cardtool/*.sv'))); bad = [f'{os.path.relpath(f, ROOT)}:{i}: {l.strip()[:90]}' for f in F for i, l in enumerate(open(f), 1) if re.search(r'IOB\s*=\s*"TRUE"', l)]
    assert len(F) > 10 and not bad, '\n'.join(bad)
    for row, end, want in CASES:
        try: r = timing(HEAD + row + end); assert want is None, f'accepted: {row}'; assert r == {'wns': 0.0, 'whs': 0.001, 'wpws': 0.0, 'total': 335507}
        except ValueError as e: assert want and want in str(e), f'{e} instead of {want}'
    try: timing('nothing'); sys.exit('a report without a summary was accepted')
    except ValueError: pass
    row = lambda i, lim, act, sl, who='a': f'{i}   {60 + i}        [get_cells {who}]\n                    [get_cells b]\n                                   Slow              {lim:.3f}       {act:.3f}      {sl:.3f}\n'; S = lambda *r: '1. Bus Skew Report Summary\n---\n\nId  Position  From\n--  --\n' + ''.join(row(i + 1, *x) for i, x in enumerate(r)) + '\n2. Bus Skew Report Per Constraint\n'; ok = [(2, 0.5, 1.5), (3, 0.25, 2.75)]
    PT = {'u/x_s1_reg': (2, 2.0), 'u/y_s1_reg': (2, 2.0)}; B = lambda *l: '\n'.join(l + (f'POINTERS 2 constraints, {sum(x[0] in "CU" for x in l)} bits, {sum(x[0] != "C" for x in l)} wrong',)) + '\n'; c = [f'COVERED {i} 2.000 u/{"xy"[i - 1]}_s1_reg[{k}] <- u/{"xy"[i - 1]}_reg[{k}]' for i in (1, 2) for k in (0, 1)]; n = 0
    for f, t, want in ((skew, S(*ok), 1.5), (skew, S(*ok, (16, 1, 15, 'dbg_hub/x')), 1.5), (skew, S(ok[0]), '1 of our 2'), (skew, S(ok[0], (16, 1, 15, 'dbg_hub/x')), '1 of our 2'), (skew, S(ok[0], (3, 3.5, -0.5)), 'violated: constraint [2]'), (skew, S(*ok, (16, 17, -1, 'dbg_hub/x')), 'violated: constraint [3]'), (skew, '', '0 of our 2'), (skew, S(*ok).split('1. Bus')[0], '0 of our 2'), (bits, B(*c), 4), (bits, B(*c[:3], 'UNCOVERED 2 2.000 u/x_s1_reg[1] <- u/y_reg[1]'), 'without a constraint'), (bits, B(*c[:2], 'EMPTY 2 2.000: 0 senders, 2 receivers: x'), 'EMPTY'),
                       (bits, B(*c).replace('4 bits', '5 bits'), '4 bits listed of 5'), (bits, '\n'.join(c), 'not complete'), (bits, '', 'not complete'),
                       (bits, B(c[0], c[1], c[0], c[0]), 'constraints [1]'), (bits, B(c[0], c[1], c[2], c[2]), 'u/y_s1_reg: bits [0, 0]'), (bits, B(*c).replace('u/y_s1', 'u/z_s1'), 'u/z_s1_reg'), (bits, B(*c).replace('2 2.000', '2 9.000'), '9.0 ns')):
        n += 1
        try: got = f(t, 2, PT) if f is bits else f(t, 2)
        except ValueError as e: got = str(e)
        assert got == want if isinstance(want, (int, float)) else isinstance(got, str) and want in got, f'{f.__name__}: {got}, want {want}'
    names = ['no_clock', 'constant_clock', 'pulse_width_clock', 'unconstrained_internal_endpoints', 'no_input_delay', 'no_output_delay', 'multiple_clock', 'generated_clocks', 'loops', 'partial_input_delay', 'partial_output_delay', 'latch_loops']
    K = lambda add={}, N=names: 'check_timing report\n\n1. checking no_clock (1)\n2. checking constant_clock (0)\n\n' + ''.join(f'{i}. checking {a} ({len(l)})\n------\n There are {len(l)} of these. (HIGH)\n\n' + ''.join(z + '\n' for z in l) + '\n' for i, a in enumerate(N, 1) for l in [FREE.get(a, '').split() + add.get(a, [])])
    for t, want in ((K(), 39), (K({'no_input_delay': ['sd_d[0]']}), "new ['sd_d[0]']"), (K({'loops': ['u_x/O']}), 'loops'), (K().replace('uart_txd\n', ''), "not there any more ['uart_txd']"), (K(N=names[:6]), '6 of 12'), ('', '0 of 12')):
        n += 1
        try: got = free(t)
        except ValueError as e: got = str(e)
        assert got == want if isinstance(want, int) else isinstance(got, str) and want in got, f'free: {got}, want {want}'
    ck = lambda p, f: f'| Clock Summary\n  clk_fb  {{0.000 5.000}}  10.000  100.000\n    clk_soc_raw    {{0.000 3.000}}         {p}           {f}         \n'; h = {'a.bit': 'a' * 64, 'b.rpt': 'b' * 64}; D = lambda d='9.000', r=166666667, s=h: f'DIVIDER {d}\nRATE {r}\n' + ''.join(f'SHA256 {v} {k}\n' for k, v in s.items()) + 'END\n'
    for f, a, want in ((clock, (ck('6.000', '166.667'),), 1000 / 6), (clock, (ck('5.917', '169.014'),), 1000 / 5.917), (clock, ('',), 'no clear clock'), (clock, (ck('6.000', '169.014'),), 'no clear clock'), (sheet, (D(), 1000 / 6, h), None), (sheet, (D('8.875', 169014085), 1000 / 6, h), 'do not agree'), (sheet, (D('9.000', 169014085), 1000 / 6, h), 'do not agree'),
                       (sheet, (D(s=h | {'a.bit': 'c' * 64}), 1000 / 6, h), "['a.bit']"), (sheet, (D(s={'a.bit': 'a' * 64}), 1000 / 6, h), "['b.rpt']"), (sheet, (D()[:-4], 1000 / 6, h), 'not complete'), (sheet, ('', 1000 / 6, h), 'missing')):
        n += 1
        try: got = f(*a)
        except ValueError as e: got = str(e)
        assert got == want if not isinstance(want, str) else isinstance(got, str) and want in got, f'{f.__name__}: {got}, want {want}'
    x = open(ROOT + '/fpga/atk_ku5_pc.xdc').read(); assert constraints(x) == 28 == len(POINTERS), f'{constraints(x)} set_bus_skew in atk_ku5_pc.xdc: a queue more or less? (14 queues, 2 pointers each)'
    for f in ('finish.tcl', 'build_ku5p_pc.tcl'):
        t = open(f'{ROOT}/fpga/{f}').read(); assert 'ptr_bits "${outdir}/ptr_bits.rpt"' in t, f'{f} does not list the bits of the pointers'; assert 'check_timing -verbose -file "${outdir}/check_timing.rpt"' in t, f'{f} does not list what has no limit'; assert 'design_sheet "${outdir}/design.txt"' in t, f'{f} does not write design.txt'
    f = ROOT + '/tools/lab/sim/mkrelease.py'; assert not os.path.exists(f) or all(k in open(f).read() for k in ('timing(rt)', 'skew(', 'bits(', 'free(', 'clock(rt)', 'sheet(')), 'mkrelease.py leaves a check out'
    print(f'test_pins: PASS ({len(F)} files, {len(CASES) + 1} timing reports, {n} reports of pointers and of ends without a limit)')
