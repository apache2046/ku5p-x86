#!/usr/bin/env python3
"""
The whole core of two revisions, clock by clock: for changes that must alter neither the function nor the timing (a register loaded more often, a late signal
taken out of an enable, copies of a flip-flop). Both simulators run the same programs; a hash over ALL outputs of x86_k62_top (memory, devices, registers,
retired instructions, queue levels, counters) is taken in every clock. The first difference is shown with its clock and the names of the outputs.

  python3 sim/ut/lockstep.py record [--seed N] [--only REGEX]
                                                            the programs: every run of the simulator in the quick regression (directed tests, corpus, random
                                                            programs with paging, interrupts, single step) is kept with its files; needs sim/tb_k62.
                                                            --only: these tasks, in addition to what is there
  python3 sim/ut/lockstep.py run REF [--new REV] [--part K/N] [--only REGEX] [--jobs N] [--same FILE ...] [--edits FILE]
                                                            REF against the working tree (or REV). --same: files that the new one takes from REF too (to leave a
                                                            change out that moves an event). --edits: a list of [file, old text, new text] that is applied to the
                                                            new one: a planted defect, which has to be found (the shortest programs first, up to the first hit)

Nothing is written outside sim/out/lockstep. Payload that nobody may look at is masked: the address of a retired instruction without its valid bit.
"""
import argparse, concurrent.futures as cf, glob, hashlib, json, os, re, shutil, struct, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = ROOT + '/sim/out/lockstep'
MASK = {f'dbg_ret_insn_pc{k}': f'dbg_ret_insn_v[{k}]' for k in range(3)}
STEP = 64                                                               # the hash is written down every so many clocks

DPI = r'''// lock.cpp: one call a clock with all outputs; LOCKTRACE=file: the running hash every STEP clocks, LOCKDUMP=a,b,file: the outputs themselves
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#include "svdpi.h"
static struct T { uint64_t h = 1469598103934665603ull, n = 0, a = 1, b = 0; FILE *t = nullptr, *d = nullptr; std::vector<uint64_t> v;
  T() { if (const char* s = getenv("LOCKTRACE")) t = fopen(s, "wb"); if (const char* s = getenv("LOCKDUMP")) { char f[1024]; unsigned long long x, y; if (sscanf(s, "%llu,%llu,%1000s", &x, &y, f) == 3) { a = x; b = y; d = fopen(f, "wb"); } } }
  ~T() { if (t) { v.push_back(n); v.push_back(h); fwrite(v.data(), 8, v.size(), t); fclose(t); } if (d) fclose(d); } } S;
extern "C" void lock_clk(const svBitVecVal* v) {
  uint64_t h = S.h; for (int i = 0; i < 128; i += 2) { h ^= (uint64_t(v[i + 1]) << 32) | v[i]; h *= 0x9E3779B97F4A7C15ull; h ^= h >> 29; }
  S.h = h; if (S.d && S.n >= S.a && S.n <= S.b) fwrite(v, 4, 128, S.d);
  if (++S.n % STEP == 0 && S.t) S.v.push_back(h); }
extern "C" void lock_field(const char* n, int w) { static FILE* f = getenv("LOCKFIELDS") ? fopen(getenv("LOCKFIELDS"), "w") : nullptr; if (f) { fprintf(f, "%s %d\n", n, w); fflush(f); } }
'''

RECORDER = r'''#!%s -IS
import json, os, shutil, sys, tempfile
D, TB = %r, %r; a = sys.argv[1:]; d = tempfile.mkdtemp(prefix='', dir=D); c = []
for i, x in enumerate(a):                                               # (files of the test: a copy; files that the simulator writes: not here)
    p = a[i - 1] if i else ''; q, f = x.split(':', 1) if p == '--extra' else ('', x)
    if p in ('--st-log', '--trace-file'): x = '/dev/null'
    elif p in ('--bin', '--extra') and os.path.exists(f): shutil.copy(f, f'{d}/{i}'); x = f'{q}:@/{i}' if q else f'@/{i}'
    c.append(x)
json.dump(c, open(d + '/cmd.json', 'w'))
if '--pm-stdin' not in a: os.execv(TB, [TB] + a)
import subprocess, threading; p = subprocess.Popen([TB] + a, stdin=subprocess.PIPE); f = open(d + '/stdin', 'wb')
def tee():                                                              # (the suite waits for the answer to every line, and in the end for our exit)
    for l in sys.stdin.buffer: f.write(l); f.flush(); p.stdin.write(l); p.stdin.flush()
    p.stdin.close()
threading.Thread(target=tee, daemon=True).start(); os._exit(p.wait())
'''


def sources(rev, d, edits=(), same=(), ref=''):
    """rtl/ and the test bench of a revision ('': the working tree), with the wrapper that watches the outputs; the files 'same' from the revision ref"""
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d + '/rtl')
    names = [os.path.relpath(f, ROOT) for f in glob.glob(ROOT + '/rtl/*')] if not rev else subprocess.run(['git', '-C', ROOT, 'ls-tree', '-r', '--name-only', rev, 'rtl/'], capture_output=True, text=True, check=True).stdout.split()
    for f in names + ['sim/tb_k62.cpp', 'sim/lfb_card.h']:
        if os.path.isdir(f'{ROOT}/{f}') and not rev: continue
        t = subprocess.run(['git', '-C', ROOT, 'show', f'{rev}:{f}'], capture_output=True, check=True).stdout if rev else open(f'{ROOT}/{f}', 'rb').read()
        os.makedirs(os.path.dirname(f'{d}/{f}'), exist_ok=True); open(f'{d}/{f}', 'wb').write(t)
    for f in same: open(f'{d}/{f}', 'wb').write(subprocess.run(['git', '-C', ROOT, 'show', f'{ref}:{f}'], capture_output=True, check=True).stdout)
    for f, x, y in edits:
        t = open(f'{d}/{f}').read()
        if t.count(x) != 1: sys.exit(f'--edits: the text is there {t.count(x)} times in {f}: {x[:100]!r}')
        open(f'{d}/{f}', 'w').write(t.replace(x, y))
    p = d + '/rtl/x86_k62_top.sv'; t = open(p).read(); m = re.search(r'module x86_k62_top #\((.*?)\n\) \((.*?)\n\);', t, re.S); fields = []
    for l in m[2].split('\n'):
        q = re.match(r'\s*output\s+logic\s*(?:\[[^\]]*\])?\s*(\w+)\s*(?:\[(\d+):(\d+)\])?\s*,?', l)
        if q: fields += [q[1]] if q[2] is None else [f'{q[1]}[{i}]' for i in range(int(q[2]), int(q[3]) + 1)]
    par = re.findall(r'parameter\s+bit\s+(\w+)', m[1]); e = [f'({MASK[f]} ? {f} : \'0)' if f in MASK else f for f in fields]
    w = (m[0] + '\n  import "DPI-C" function void lock_clk(input bit [4095:0] v);\n  import "DPI-C" function void lock_field(input string n, input int w);\n'
         f'  x86_k62_core #({", ".join(f".{x}({x})" for x in par)}) u_core (.*);\n  localparam int W = $bits({{{", ".join(fields)}}});\n'
         f'  wire [W-1:0] lock_all = {{{", ".join(e)}}};\n  initial begin if (W > 4096) $fatal(1, "more than 4096 bits"); {" ".join(f"""lock_field("{f}", $bits({f}));""" for f in fields)} end\n'
         '  always_ff @(posedge clk) lock_clk(4096\'(lock_all));\nendmodule\n')
    open(p, 'w').write(t.replace('module x86_k62_top #(', 'module x86_k62_core #(') + '\n' + w); open(d + '/lock.cpp', 'w').write(DPI.replace('STEP', str(STEP)))


def build(d, jobs):
    """the simulator of such a directory; built again only when a source differs"""
    src = sorted(glob.glob(d + '/rtl/*.sv') + [d + '/lock.cpp'] + glob.glob(d + '/sim/*')); k = hashlib.sha256(b''.join(open(f, 'rb').read() for f in src)).hexdigest()[:16]; exe = f'{OUT}/tb_{k}'
    if not os.path.exists(exe):
        mk = open(ROOT + '/Makefile').read(); rtl = re.findall(r'rtl/\w+\.sv', mk[:mk.index('.PHONY')])
        r = subprocess.run(['nice', '-n', '15', 'verilator', '--cc', '--exe', '--build', '-j', str(jobs), '-O3', '--x-assign', '0', '-CFLAGS', '-O2', '-Wno-fatal', '-Wno-lint', '-Wno-style', '-DSIMULATION', '--top-module', 'x86_k62_top',
                            '-Mdir', 'obj', '-o', exe, *rtl, 'sim/tb_k62.cpp', 'lock.cpp'], cwd=d, capture_output=True, text=True)
        if r.returncode: sys.exit((r.stdout + r.stderr)[-3000:])
        shutil.rmtree(d + '/obj')
    return exe


def one(exe, p, env):
    """a program, as the suite started it; returns the message of an assertion"""
    c = [x.replace('@/', p + '/') for x in json.load(open(p + '/cmd.json'))]; i = open(p + '/stdin') if os.path.exists(p + '/stdin') else subprocess.DEVNULL
    r = subprocess.run(['nice', '-n', '15', exe, *c], stdin=i, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env={**os.environ, **env})
    if r.returncode in (-2, -9, -15): raise SystemExit('stopped from outside')                         # (its trace must not be kept)
    r = r.stdout.decode('latin-1')
    m = re.search(r'%(?:Fatal|Error): (.*)', r); return m[1].strip()[:240] if m else ''


def trace(exe, p):
    """[hash after every STEP clocks ..., clocks, hash at the end]; kept, because REF is used again and again"""
    f = f'{p}/{os.path.basename(exe)}'
    if not os.path.exists(f): one(exe, p, {'LOCKTRACE': f + '.part'}); os.rename(f + '.part', f)
    b = open(f, 'rb').read(); return struct.unpack(f'<{len(b) // 8}Q', b) or (0, 0)                      # (nothing written: an assertion has stopped it)


def explain(a, b, p, k):
    """the first clock with a difference in the steps from k on, and the outputs that differ"""
    F = p + '/fields'; D = []; E = []
    for n, e in enumerate((a, b)): E.append(one(e, p, {'LOCKDUMP': f'{k * STEP},{(k + 1) * STEP - 1},{p}/dump{n}', 'LOCKFIELDS': F})); D.append(open(f'{p}/dump{n}', 'rb').read()); os.remove(f'{p}/dump{n}')
    if E[0] != E[1]: return f'assertion: {E[1] or "none"}' + (f' (REF: {E[0]})' if E[0] else '')
    W = {l.split()[0]: int(l.split()[1]) for l in open(F)}.items(); os.remove(F)                            # (--pm-stdin: once for every case)
    for c in range(min(len(D[0]), len(D[1])) // 512):
        x, y = (int.from_bytes(d[c * 512:(c + 1) * 512], 'little') for d in D)
        if x != y:
            o = sum(w for _, w in W); r = []
            for n, w in W: o -= w; u, v = (x >> o) & ((1 << w) - 1), (y >> o) & ((1 << w) - 1); r += [f'{n} {u:x}/{v:x}'] if u != v else []
            return f'clock {k * STEP + c}: ' + ', '.join(r[:8])
    return 'one of them ends earlier'


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('what', choices=['record', 'run']); ap.add_argument('ref', nargs='?'); ap.add_argument('--new', default=''); ap.add_argument('--part', default='1/1')
    ap.add_argument('--only'); ap.add_argument('--jobs', type=int, default=3); ap.add_argument('--edits'); ap.add_argument('--same', nargs='*', default=[]); ap.add_argument('--seed', default='1'); a = ap.parse_args(); P = OUT + '/programs'; t0 = time.time()
    if a.what == 'record':
        if not a.only: shutil.rmtree(P, ignore_errors=True)
        os.makedirs(P, exist_ok=True); tb, real = ROOT + '/sim/tb_k62', OUT + '/tb_real'; os.replace(tb, real)                             # (some suites know only this name)
        try:
            open(tb, 'w').write(RECORDER % (sys.executable, P, real)); os.chmod(tb, 0o755)
            subprocess.run(['nice', '-n', '15', sys.executable, ROOT + '/sim/regress.py', 'quick', '--jobs', str(a.jobs), '--seed', a.seed, '--no-build', '--only', a.only or '^(directed|corpus|random|speed)$'])
        finally: os.replace(real, tb)
        print(len(os.listdir(P)), 'programs in', P); return
    k, n = map(int, a.part.split('/')); L = sorted(os.listdir(P), key=lambda x: hashlib.md5(x.encode()).digest())[k - 1::n]; L = [p for p in L if not a.only or re.search(a.only, ' '.join(json.load(open(f'{P}/{p}/cmd.json'))))]
    sources(a.ref, OUT + '/ref'); sources(a.new, OUT + '/new', json.load(open(a.edits)) if a.edits else (), a.same, a.ref); A, B = build(OUT + '/ref', a.jobs), build(OUT + '/new', a.jobs); t1 = time.time()
    if a.edits: size = {p: os.path.getsize(f'{P}/{p}/{os.path.basename(A)}') if os.path.exists(f'{P}/{p}/{os.path.basename(A)}') else 1 << 60 for p in L}; L.sort(key=size.get)
    def go(p):
        x, y = trace(A, f'{P}/{p}'), trace(B, f'{P}/{p}')
        if a.edits and A != B: os.remove(f'{P}/{p}/{os.path.basename(B)}')
        return p, x, y
    bad = []; clocks = ran = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for f in cf.as_completed([ex.submit(go, p) for p in L]):
            p, x, y = f.result(); clocks += x[-2]; ran += 1
            if x != y: bad.append((next((i for i, (u, v) in enumerate(zip(x[:-2], y[:-2])) if u != v), max(min(len(x), len(y)) - 2, 0)), p, x[-2], y[-2]))
            if x != y and a.edits: ex.shutdown(cancel_futures=True); break
    if a.edits: os.remove(B)
    else:
        for i, p, u, v in sorted(bad)[:4]: print(f'  {P}/{p}: {u} and {v} clocks; ' + explain(A, B, f'{P}/{p}', i))
    if a.edits: print(f'  defect ' + (f'found after {ran} programs, {clocks} clocks: ' + (f'an assertion stops the program' if not bad[0][3] else f'first difference in clock {bad[0][0] * STEP} to {bad[0][0] * STEP + STEP - 1}') if bad else f'NOT found in {ran} programs, {clocks} clocks')); sys.exit(not bad)
    print(f'{len(L)} programs, {clocks} clocks: ' + (f'{len(bad)} programs differ' if bad else 'all outputs are equal in every clock') + f' ({t1 - t0:.0f} s to build, {time.time() - t1:.0f} s to run)'); sys.exit(bool(bad))


if __name__ == '__main__':
    main()
