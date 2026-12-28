#!/usr/bin/env python3
"""
One command for the regression after a change of the SystemVerilog code.

  make regress             quick: lint, module benches, all directed tests, the corpus of programs that once failed, new random programs, probes (minutes)
  make regress-full        the same with many more random programs and the long comparisons
  make regress-soc         the PC around the core: chipset, disk, network, VESA modes, drawing engine, video memory (builds the SoC simulator); the drawing
                           engine also as Vivado's netlist (sim/ut/gate.py, needs the Vivado container)
  make regress-mutants     puts every known defect back into a copy of the RTL, one at a time: the named tests have to find it (checks the tests)

  python3 sim/regress.py [quick|full|soc|mutants] [--only REGEX] [--list] [--jobs N] [--seed N] [--tb FILE] [--no-build]

The simulator is built when a source is newer. Every task is a process of its own; output of failed ones: sim/out/regress/<task>.log. Random programs use new
seeds every day (--seed repeats a run). A new defect gets a directed test, a module bench or a program in tests/corpus, and an entry in tests/mutants.json.
"""
import argparse, concurrent.futures as cf, glob, importlib.util, json, os, random, re, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM, OUT, CORPUS = ROOT + '/sim', ROOT + '/sim/out/regress', ROOT + '/tests/corpus'
ME = os.path.abspath(__file__)
SILICON = os.environ.get('SILICON386', os.path.dirname(ROOT) + '/x86_graphics_reference_library/verification/80386-silicon/v1_ex_real_mode')      # (20 files; all 941: github.com/SingleStepTests/80386)
CACHES = ['rtl/l1i_cache.sv', 'rtl/l1d_cache.sv', 'rtl/l2_uram_cache.sv', 'sim/ut/caches_wrap.sv', 'sim/ut/caches.cpp']
MULDIV = ['rtl/x86_k62_pkg.sv', 'rtl/int_muldiv.sv', 'sim/ut/muldiv_wrap.sv', 'sim/ut/muldiv.cpp']
TRANS = ['rtl/x87_trans_rom.sv', 'rtl/x87_trans.sv', 'sim/ut/trans_wrap.sv', 'sim/ut/trans.cpp']
RANDOM = ('--x-assign', 'unique', '--x-initial', 'unique')           # registers without reset start with random values


def python():
    """an interpreter with unicorn"""
    for p in (sys.executable, ROOT + '/sim/.venv/bin/python', ROOT + '/.venv/bin/python', ROOT + '/.build/lab/venv/bin/python', '/tmp/kudbg/venv/bin/python3', 'python3'):
        try:
            if subprocess.run([p, '-c', 'import unicorn'], capture_output=True).returncode == 0: return p
        except OSError: pass
    sys.exit('no python with the package "unicorn" (pip install unicorn)')


def module(n):
    sys.path.insert(0, SIM); sp = importlib.util.spec_from_file_location(n, f'{SIM}/{n}.py'); m = importlib.util.module_from_spec(sp); sys.modules[n] = m; sp.loader.exec_module(m); return m


def newer(target, files):
    return not os.path.exists(target) or any(os.path.getmtime(f) > os.path.getmtime(target) for f in files)


def verilate(top, src, exe, mdir, extra=()):
    return ['verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', '0', '-CFLAGS', '-O3', '-Wno-fatal', '-Wno-lint', '-DSIMULATION', '--top-module', top, '-Mdir', mdir, '-o', exe, *extra, *src]


# ---- single tasks (run in a process of their own: regress.py --one ...)
def one(a, tb):
    k = a[0]
    if k == 'func':                                                     # a test function of one of the directed suites
        m = module(a[1])
        for n in ('TB', 'TB_BIN', 'tb_k62'):
            if hasattr(m, n): setattr(m, n, tb)
        getattr(m, a[2])(); return 0
    if k == 'corpus':
        t = open(a[1]).read(); h = json.loads(re.match(r'; corpus (.*)', t)[1]); s = a[1][:-4] + '.shell'; shell = open(s).read() if os.path.exists(s) else None
        if h['kind'] == 'lfb': r = module('fuzz_lfb').one((tb, h['seed'], []), t, shell)[1]
        elif h['kind'] == 'tags': r = module('fuzz_tags').one((tb, h['seed']), t, shell)[1]
        else: F = module('fuzz_unicorn'); F.TB = tb; r = '' if F.run_one(h['cat'], h['seed'], t, verbose_fail=False, sysmode={'sys': True, 'tf': 'tf'}.get(h['mode'], False), shell=shell)[0] else 'wrong registers'
        print(r or 'right'); print('guards against:', h['guards'], '- repaired in', h['fixed']); return bool(r)
    if k == 'fuzz':                                                     # category, mode, first seed, number
        F = module('fuzz_unicorn'); F.TB = tb; cat, mode, s0, n = a[1], a[2], int(a[3]), int(a[4]); bad = 0
        for s in range(s0, s0 + n):
            if not F.run_one(cat, s, F.CATEGORIES[cat][0](random.Random(s)), sysmode={'sys': True, 'tf': 'tf'}.get(mode, False))[0]: bad += 1; print(f'repeat with: python3 sim/regress.py --one fuzz {cat} {mode} {s} 1')
        return bool(bad)
    if k == 'soc':                                                      # a script of the SoC suite
        return subprocess.run([sys.executable, *a[1:]], cwd=ROOT).returncode
    raise SystemExit(f'unknown task {a}')


def functions(n):
    return re.findall(r'^def (test_\w+)\(\)', open(f'{SIM}/{n}.py').read(), re.M)


def tasks(tier, py, tb, seed, jobs):
    """[(group, name, command, guards)]"""
    me = [py, '-B', ME, '--tb', tb, '--one']; T = []; full = tier == 'full'
    exe = f'{SIM}/obj_caches/caches'
    for s in range(1, (33 if full else 9)): T.append(('module', f'caches_{s}', [exe, '6000000' if full else '1500000', str(seed + s)], 'caches: lost stores, stale instruction lines, hangs'))
    for s in range(1, 3): T.append(('module', f'muldiv_{s}', [f'{SIM}/obj_muldiv/muldiv', '20000000' if full else '1000000', str(seed + s)], 'DIV/IDIV: quotient, remainder, #DE with operands of every size'))
    for s in range(1, 4 if full else 3): T.append(('module', f'trans_{s}', [f'{SIM}/obj_trans/trans', '1000000' if full else '60000', str(seed + s)], 'sine, cosine, arc tangent, logarithm, 2^x - 1, remainder against exact values: every operand region, pairs, aborts'))
    if os.path.exists(ROOT + '/tools/x87_trans_gen.py'): T.append(('module', 'x87_trans_rom', [py, '-B', ROOT + '/tools/x87_trans_gen.py', '--compare', '--check', '400' if full else '40', '--seed', str(seed)], 'tables and microprograms are those of the generator'))
    for n in ('int_alu', 'uop_dec', 'x87_expand', 'x87_rem'): T.append(('module', 'eq_' + n, [py, '-B', SIM + '/ut/eq.py', n, '--jobs', '2'], 'function unchanged since the verified version'))
    for f in ('ut0_vivado_synth_safety_lint', 'ut1_len_dec', 'ut2_ddr4_bridge', 'ut2b_l2_ddr4_pipe', 'ut4_hdmi_av', 'ut5_server', 'ut5b_pcf8563_rtc', 'ut5c_ata_ide', 'ut5d_atapi'): T.append(('module', f, me + ['func', 'run_ut_suite', f], ''))
    T.append(('module', 'win_post', ['make', '-C', ROOT, 'win-post'], 'posted writes into the window at A0000h in every mode: order, banks, planes'))
    T.append(('module', 's3_model', ['make', '-C', ROOT, 's3-model'], 'drawing engine against a software model: line ends, bases, colours'))
    T.append(('module', 'vid_scaler', ['make', '-C', ROOT, 'vid-scaler'], 'HDMI scaler: every kind of source mode, no torn picture, sync positions'))
    T.append(('module', 's3_cursor', ['make', '-C', ROOT, 's3-cursor'], 'hardware cursor in one piece when it is moved while it is displayed'))
    T.append(('module', 'console_uart', [py, '-B', SIM + '/test_console_uart.py'], 'serial line of COM1 at every clock that may be chosen after routing'))
    T.append(('module', 'audio_cdc', ['make', '-C', ROOT, 'audio-cdc'], 'samples of the sound card from one clock to the other: no mixture of the bits of two'))
    if os.path.exists(ROOT + '/tools/lab/names.py'): T.append(('module', 'script_names', [py, '-B', ROOT + '/tools/lab/names.py'], 'no script uses a name that is defined nowhere (a forgotten import shows only when the line runs)'))
    T.append(('module', 'link', ['make', '-C', ROOT, 'link'], 'network, disk store, input packets: a host that loses, repeats, damages and overtakes packets, is restarted, brings another disk'))
    T.append(('module', 'card', ['make', '-C', ROOT, 'card', f'CARD_SEED={seed}'], 'disk from the microSD card: every kind of card, pulled out, exchanged, damaged; menu, host or card; a written sector is never lost or old again'))
    T.append(('module', 'card_tool', ['make', '-C', ROOT, 'card-tool'], 'the bitstream that writes the card, with its real program over UDP: faults of the card and of the network, the card pulled out'))
    T.append(('module', 'mkcard', [py, '-B', SIM + '/test_mkcard.py', str(seed)], 'image of the card: a FAT16 partition made smaller with random trees, places of the disks, wrong wishes'))
    T.append(('module', 'pins', [py, '-B', SIM + '/test_pins.py'], 'no register in an I/O block, whose clock limit is lower; the release script refuses setup, hold and pulse width violations'))
    T.append(('module', 'vhid', ['make', '-C', ROOT, 'vhid'], 'virtual keyboard and mouse: every byte, answer, movement and click as a BIOS, a DOS driver and Windows 98 read them; nothing hangs'))
    for m in ('test_win98_std', 'test_sys_m12', 'test_paging_m13', 'test_nt5'):
        for f in functions(m): T.append(('directed', f if m == 'test_win98_std' else m.split('_')[1] + f[4:], me + ['func', m, f], ''))
    for f in ('unit_tests', 'func_conformance', 'test_mode16_seg', 'test_x87_trans', 'test_protected_mode', 'diff_unicorn'):
        if f != 'test_protected_mode' or os.path.isdir(os.path.dirname(ROOT) + '/x86_graphics_reference_library/verification/80386-protected/v1'): T.append(('directed', f, [py, '-B', f'{SIM}/{f}.py'], ''))      # (its cases are not in the repository)
    for f in sorted(glob.glob(CORPUS + '/*.asm')): T.append(('corpus', os.path.basename(f)[:-4], me + ['corpus', f], ''))
    cats = re.findall(r'^    "(\w+)":\s+\(gen_\w+,\s+(\d+)\)', open(SIM + '/fuzz_unicorn.py').read(), re.M); k = 1.5 if full else 0.15
    for i, (c, n) in enumerate(cats):
        for j, mode in enumerate(('plain', 'sys', 'tf')):
            if mode == 'tf' and not full and c in ('tlb_storm', 'mem_conflict', 'smc_hot', 'fp_sq_fwd', 'fp_queue'): continue        # minutes a program
            n1 = max(2, round(int(n) * k * (0.15 if mode == 'tf' else 1))); step = max(2, n1 // (8 if full else 1))
            for p, s in enumerate(range(0, n1, step)): T.append(('random', f'{c}_{mode}_{p}', me + ['fuzz', c, mode, str(seed * 100 + i * 7000 + j * 2000 + s), str(min(step, n1 - s))], ''))
    n = 1200 if full else 60
    T.append(('random', 'frame_buffer', [py, '-B', SIM + '/fuzz_lfb.py', '--tb', tb, '--seeds', str(n), '--base', str(seed * 1000), '--jobs', '4' if full else '2'], 'early frame buffer reads next to device accesses'))
    T.append(('random', 'frame_buffer_late_dev', [py, '-B', SIM + '/fuzz_lfb.py', '--tb', tb, '--seeds', str(n), '--base', str(seed * 1000 + 500000), '--only', 'late_dev', '--no-irq', '--jobs', '4' if full else '2'], 'a device write between the doublewords of an early frame buffer read'))
    T.append(('random', 'rep_io', [py, '-B', SIM + '/fuzz_rep_io.py', '--tb', tb, '--seeds', str(1000 if full else 40), '--base', str(seed * 1000), '--jobs', '4' if full else '2'], 'REP INS / OUTS: an element read twice, lost, or before its fault; registers in interrupts and faults'))
    T.append(('random', 'tag_word', [py, '-B', SIM + '/fuzz_tags.py', '--tb', tb, '--seeds', str(n), '--base', str(seed * 1000), '--jobs', '2'], 'x87 / MMX tag word'))
    T.append(('module', 'x87_exact', [py, '-B', SIM + '/x87_exact.py', '--tb', tb, '--n', '300000' if full else '10000', '--seed', str(seed)], 'x87 against exact arithmetic: rounding, precision, NaN, denormal results, transcendental instructions'))
    T.append(('module', 'voodoo_random', [py, '-B', SIM + '/test_voodoo_random.py', '--seeds', '1:300' if full else '1:60', '--jobs', '4' if full else '2'], 'random operations on the 3D card: memory, counters, order of what follows a triangle'))
    T.append(('module', 'voodoo_card', [py, '-B', SIM + '/test_voodoo_card.py', str(seed)], 'the 3D card on its bus: queues, memory port, configuration, posted writes'))
    T.append(('directed', 'isa_sys', [py, '-B', SIM + '/test_isa_sys.py', '--tb', tb, *(['--full'] if full else [])], 'LOCK, gates, limits, restart after page faults, privileges, undefined opcodes'))
    for mode in ('sys', 'pf'): T.append(('random', f'isa_forms_{mode}', [py, '-B', SIM + '/fuzz_isa.py', '--tb', tb, '--mode', mode, '--n', '1500' if full else '40', '--seed', str(seed * 1000), '--jobs', '4' if full else '2'], 'instruction forms that the other generators never make; pf: page faults at any instruction'))
    T.append(('random', 'page_faults', [py, '-B', SIM + '/fuzz_isa.py', '--tb', tb, '--mode', 'pf', '--cat', 'all', '--n', '60' if full else '2', '--seed', str(seed * 1000), '--jobs', '4' if full else '2'], 'every random category with absent and read-only pages'))
    if os.path.isdir(SILICON):
        for mode in ('real', 'v86', 'pm16', 'pm32r3', 'limit'): T.append(('directed', f'silicon386_{mode}', [py, '-B', SIM + '/silicon386.py', SILICON, '--tb', tb, '--mode', mode, '--per-file', '200' if full else '25' if mode != 'limit' else '6', '--jobs', '2'], 'results of a real 80386'))
    b = sorted(glob.glob(ROOT + '/tests/baselines/r*.json'), key=lambda p: int(re.findall(r'\d+', os.path.basename(p))[0]))
    T.append(('speed', 'probes', [py, '-B', SIM + '/run_perf_suite.py', '--tb', tb, '--mode', 'fast' if full else 'probes', '--ddr-lat', '25', '--fmax', '160', *(['--compare', b[-1], '--fail-on-regress', '2.0'] if b else [])], 'no probe slower than the last baseline'))
    return T


def soc_tasks(py):
    me = [py, '-B', ME, '--one']
    T = [('soc', os.path.basename(f)[:-3], me + ['soc', f], '') for f in ('sim/test_soc_m2.py', 'sim/test_pc_chipset_std.py', 'sim/test_ide_win98.py', 'sim/test_cdrom_soc.py', 'sim/test_mouse_soc.py', 'sim/test_vesa_modes.py')]
    T.append(('soc', 'card_soc', [py, '-B', SIM + '/test_card_soc.py', '--build'], 'the whole FPGA with a card in the slot: BIOS, menu, keys, reset, the disk that was chosen'))
    T += [('soc', n, ['make', '-C', ROOT, n], '') for n in ('s3-crtc', 's3-model', 's3-big', 'vid-port', 's3-accel-cmp')]
    T.append(('soc', 'vgawr', [py, '-B', SIM + '/soc_vgawr.py', '--check'], 'clocks for each write into the window at A0000h'))
    T.append(('soc', 'rep_io_soc', [py, '-B', SIM + '/soc_rep_io.py', '--check'], 'clocks for each element of REP INS / OUTS at the port of the disk controller'))
    T.append(('soc', 'gate_s3_accel', [py, '-B', SIM + '/ut/gate.py', 's3_accel'], 'synthesis that changes the function (DSP cascade with a constant -1, bitstream s13)'))
    return T + [('soc', 'frame_buffer_soc', [py, '-B', SIM + '/fuzz_lfb.py', '--soc', '--seeds', '24', '--jobs', '4'], '')]


def run(T, jobs, verbose):
    os.makedirs(OUT, exist_ok=True); t0 = time.time(); res = {}; bad = []; TF = OUT + '/times.json'; times = json.load(open(TF)) if os.path.exists(TF) else {}
    T = sorted(T, key=lambda t: -times.get(t[1], 60))                   # the long ones first

    def go(t):
        g, n, c, w = t; t1 = time.time()
        try: r = subprocess.run(c, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', timeout=7200); rc, o = r.returncode, r.stdout
        except subprocess.TimeoutExpired as e: rc, o = 'time is up', str(e.stdout or '')
        open(f'{OUT}/{n}.log', 'w').write(' '.join(c) + '\n' + o); return t, rc, o, time.time() - t1

    with cf.ThreadPoolExecutor(jobs) as ex:
        for f in cf.as_completed([ex.submit(go, t) for t in T]):
            (g, n, c, w), rc, o, dt = f.result(); r = res.setdefault(g, [0, 0, 0.0, '']); r[0] += rc == 0; r[1] += 1; r[2] += dt
            if dt > float(r[3].split()[1] if r[3] else 0): r[3] = f'{n} {dt:.0f}'
            times[n] = round(dt, 1)
            if verbose or rc: print(f'  {"ok  " if rc == 0 else "FAIL"} {g:9s} {n:44s} {dt:5.0f} s' + ('' if rc == 0 else f'  ({rc}) {OUT}/{n}.log'), flush=True)
            if rc: bad.append(n); L = [l for l in o.strip().split('\n') if l.strip()]; print('\n'.join('         ' + l[:230] for l in ([l for l in L if re.search('FAIL|WRONG|HANG|DEADLOCK|rror|differ', l)] or L)[-6:]), flush=True)
    json.dump(times, open(TF, 'w'))
    for g, r in res.items(): print(f'  {"ok  " if r[0] == r[1] else "FAIL"} {g:9s} {r[0]}/{r[1]}   (longest: {r[3]} s)')
    return bad, time.time() - t0


def build(py, tb, jobs, soc=False):
    t0 = time.time(); R = [f for f in glob.glob(ROOT + '/rtl/*.sv')]
    r = subprocess.run(['make', 'lint'], cwd=ROOT, capture_output=True, text=True); e = [l for l in (r.stdout + r.stderr).split('\n') if re.search('%(Error|Warning)', l)]
    if r.returncode or e: print('\n'.join(e[:12])); sys.exit('!!! lint')
    B = []
    if tb == SIM + '/tb_k62' and newer(tb, R + [SIM + '/tb_k62.cpp', SIM + '/lfb_card.h', SIM + '/rep_io_port.h']): B.append(['make', 'build'])
    if newer(SIM + '/obj_caches/caches', [ROOT + '/' + f for f in CACHES]): os.makedirs(SIM + '/obj_caches', exist_ok=True); B.append(verilate('caches_wrap', CACHES, 'caches', 'sim/obj_caches'))
    if newer(SIM + '/obj_muldiv/muldiv', [ROOT + '/' + f for f in MULDIV]): os.makedirs(SIM + '/obj_muldiv', exist_ok=True); B.append(verilate('muldiv_wrap', MULDIV, 'muldiv', 'sim/obj_muldiv'))
    if newer(SIM + '/obj_trans/trans', [ROOT + '/' + f for f in TRANS + ['sim/ut/trans_hard.h']]): os.makedirs(SIM + '/obj_trans', exist_ok=True); B.append(verilate('trans_wrap', TRANS, 'trans', 'sim/obj_trans', RANDOM))
    if soc: B.append(['make', 'soc-build', 'SOC_VFLAGS=-GS3_MB=4'])
    with cf.ThreadPoolExecutor(2) as ex:
        for c, r in zip(B, ex.map(lambda c: subprocess.run(c, cwd=ROOT, capture_output=True, text=True), B)):
            if r.returncode: print((r.stdout + r.stderr)[-3000:]); sys.exit('!!! ' + ' '.join(c)[:200])
    print(f'  ok   build     lint{", simulators" if B else ""} ({time.time() - t0:.0f} s)', flush=True)


def mutants(py, only, jobs, seed):
    """every known defect, one at a time, in a copy of the sources; the tests named in tests/mutants.json must fail"""
    M = json.load(open(ROOT + '/tests/mutants.json')); M = [m for m in M if not only or re.search(only, m['name'])]
    os.environ['GIT_DIR'] = subprocess.run(['git', 'rev-parse', '--absolute-git-dir'], cwd=ROOT, capture_output=True, text=True).stdout.strip()        # (for benches that compare with an earlier revision)

    def go(m):
        t0 = time.time(); D = tempfile.mkdtemp(prefix='mut_' + m['name'][:20] + '_')
        try:
            for d in ('rtl', 'sim', 'tests'): shutil.copytree(f'{ROOT}/{d}', f'{D}/{d}', ignore=shutil.ignore_patterns('obj_*', 'out', '__pycache__', 'tb_*[!p]'), symlinks=True)
            for d in ('soc/vendor', 'soc/firmware', 'soc/net', 'soc/cardtool', 'soc/sim/win_post', 'soc/sim/s3_accel_cmp', 'soc/sim/s3_big', 'soc/sim/s3_crtc'): shutil.copytree(f'{ROOT}/{d}', f'{D}/{d}', ignore=shutil.ignore_patterns('obj_*', 'tb_win_post', 'tb_s3_accel', 'tb_s3_big', 'tb_s3_crtc'))
            for f in glob.glob(ROOT + '/soc/*.sv'): shutil.copy(f, D + '/soc/')
            shutil.copytree(ROOT + '/soc/voodoo', D + '/soc/voodoo'); os.makedirs(D + '/fpga'); [shutil.copy(ROOT + '/fpga/' + x, D + '/fpga/') for x in ('build_ku5p_pc.tcl', 'soc_clock.tcl')]; shutil.copy(ROOT + '/Makefile', D); os.makedirs(D + '/tools', exist_ok=True); [shutil.copy(f, D + '/tools/') for f in glob.glob(ROOT + '/tools/*.py')]
            for f in glob.glob(SIM + '/tb_*.cpp'): shutil.copy(f, D + '/sim/')
            for f, x, y in m['edits']:
                t = open(f'{D}/{f}').read()
                if t.count(x) != 1: return m, None, f'the text to change is there {t.count(x)} times: {x[:90]}', time.time() - t0
                open(f'{D}/{f}', 'w').write(t.replace(x, y))
            r = subprocess.CompletedProcess([], 0, '', '')
            if any(n.startswith('caches') for n in m['tests']): r = subprocess.run(verilate('caches_wrap', CACHES, 'caches', 'sim/obj_caches'), cwd=D, capture_output=True, text=True)
            if any(n.startswith('muldiv') for n in m['tests']): r = subprocess.run(verilate('muldiv_wrap', MULDIV, 'muldiv', 'sim/obj_muldiv'), cwd=D, capture_output=True, text=True)
            if any(n.startswith('trans_') for n in m['tests']): r = subprocess.run(verilate('trans_wrap', TRANS, 'trans', 'sim/obj_trans', RANDOM), cwd=D, capture_output=True, text=True)
            if r.returncode == 0 and not all(re.match('caches|muldiv|trans_|audio_cdc|console_uart|win_post|s3_model|vid_scaler|s3_cursor|link|vhid|vid-port|ut5_server|ut5d_atapi|card|mkcard|pins|voodoo', n) for n in m['tests']): r = subprocess.run(['make', 'build'], cwd=D, capture_output=True, text=True)
            if r.returncode: return m, None, 'build: ' + (r.stdout + r.stderr)[-400:], time.time() - t0
            found = []
            for n in m['tests']:
                f = nk = 0
                for i in range(m.get('repeat', 1)):              # (a rare one: more seeds until it is found)
                    k = [t for t in tasks('quick', py, D + '/sim/tb_k62', seed + 100 * i, 2) + soc_tasks(py) if re.fullmatch(n, t[1])]
                    if not k: return m, None, f'no test {n}', time.time() - t0
                    for g, name, c, w in k:
                        c = [x if x == py else x.replace(ROOT, D) for x in c]; nk += 1
                        try: f += subprocess.run(c, cwd=D, stdin=subprocess.DEVNULL, capture_output=True, timeout=900).returncode != 0
                        except subprocess.TimeoutExpired: f += 1
                    if f: break
                found.append((n, f, nk))
            return m, all(f for _, f, _ in found), ', '.join(f'{n} {f}/{k}' for n, f, k in found), time.time() - t0
        finally: shutil.rmtree(D, ignore_errors=True)

    bad = 0
    with cf.ThreadPoolExecutor(max(1, jobs // 4)) as ex:
        for f in cf.as_completed([ex.submit(go, m) for m in M]): m, ok, t, dt = f.result(); bad += ok is not True; print(f'  {"found    " if ok else "ERROR    " if ok is None else "NOT FOUND"} {m["name"]:34s} {t[:200]}  ({dt:.0f} s)', flush=True)
    print(f'=== {len(M) - bad}/{len(M)} known defects are found by their tests ==='); return bad


def main():
    if '--one' in sys.argv:
        i = sys.argv.index('--one'); tb = sys.argv[sys.argv.index('--tb') + 1] if '--tb' in sys.argv[:i] else SIM + '/tb_k62'; sys.exit(one(sys.argv[i + 1:], tb))
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('tier', nargs='?', default='quick', choices=['quick', 'full', 'soc', 'mutants'])
    ap.add_argument('--only', help='only tasks (or mutants) whose name matches'); ap.add_argument('--list', action='store_true'); ap.add_argument('--jobs', type=int, default=max(2, (os.cpu_count() or 8) // 2)); ap.add_argument('--seed', type=int, default=int(time.strftime('%y%j'))); ap.add_argument('--tb', default=SIM + '/tb_k62'); ap.add_argument('--no-build', action='store_true'); ap.add_argument('-v', action='store_true', help='one line for every task')
    a = ap.parse_args(); py = python()
    if a.tier == 'mutants': sys.exit(mutants(py, a.only, a.jobs, a.seed))
    T = soc_tasks(py) if a.tier == 'soc' else tasks(a.tier, py, a.tb, a.seed, a.jobs)
    if a.only: T = [t for t in T if re.search(a.only, t[1]) or re.search(a.only, t[0])]
    if a.list: print('\n'.join(f'{g:9s} {n:44s} {w}' for g, n, c, w in T)); return
    print(f'=== regression ({a.tier}): {len(T)} tasks, {a.jobs} at a time, seed {a.seed} ===', flush=True)
    if not a.no_build: build(py, a.tb, a.jobs, a.tier == 'soc')
    bad, dt = run(T, a.jobs, a.v)
    print(f'=== REGRESSION {"FAILED: " + ", ".join(bad[:12]) if bad else "PASSED"} ({len(T) - len(bad)}/{len(T)} tasks, {dt:.0f} s, seed {a.seed}) ==='); sys.exit(bool(bad))


if __name__ == '__main__':
    main()
