#!/usr/bin/env python3
"""test_pins.py: s34c to s34h had the registers at the pins of the microSD slot in the I/O blocks of an HD bank: these need 8 ns a period, their clock has 4 ns. Vivado says it only in the pulse width column of the timing summary,
and nobody looked there. Checked here: no register in soc/ asks for an I/O block (IOB = "TRUE"; the network has its own IDDRE1 and ODDRE1), and timing(), which the release script uses, refuses a report with any kind of violation"""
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
    print(f'test_pins: PASS ({len(F)} files, {len(CASES) + 1} reports)')
