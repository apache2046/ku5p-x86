#!/usr/bin/env python3
"""
One command for the regression after a change of the SystemVerilog code.

  make regress             quick: lint, module benches, all directed tests, the corpus of programs that once failed, new random programs, probes (minutes)
  make regress-full        the same with many more random programs and the long comparisons
  make regress-soc         the PC around the core: chipset, disk, network, VESA modes, drawing engine, video memory (builds the SoC simulator); the drawing
                           engine also as Vivado's netlist (sim/ut/gate.py, needs the Vivado container)
  make regress-mutants     puts every known defect back into a copy of the sources, one at a time: the named tests have to find it (checks the tests). Before that each
                           of these tests has to pass in an unchanged copy; what cannot be built or cannot run is an ERROR, never "found"

  python3 sim/regress.py [quick|full|soc|mutants] [--only REGEX] [--list] [--jobs N] [--seed N] [--tb FILE] [--no-build]

The simulator is built when a source is newer. Every task is a process of its own; output of failed ones: sim/out/regress/<task>.log. Random programs use new
seeds every day (--seed repeats a run). A new defect gets a directed test, a module bench or a program in tests/corpus, and an entry in tests/mutants.json.
"""
import argparse, collections, concurrent.futures as cf, glob, importlib.util, json, os, random, re, shutil, signal, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM, OUT, CORPUS = ROOT + '/sim', ROOT + '/sim/out/regress', ROOT + '/tests/corpus'
ME = os.path.abspath(__file__)
REF386 = '.build/lab/ref386'                                            # 16 more files, with memory operands: tests/ref386.txt
SILICON = [os.environ.get('SILICON386', os.path.dirname(ROOT) + '/x86_graphics_reference_library/verification/80386-silicon/v1_ex_real_mode'), f'{ROOT}/{REF386}/v1_ex_real_mode']      # (20 files; all 941: github.com/SingleStepTests/80386)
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
    T.append(('module', 'pins', [py, '-B', SIM + '/test_pins.py'], 'no register in an I/O block, whose clock limit is lower; the release script refuses setup, hold and pulse width violations, and a pointer between two clocks with a bit that has no limit'))
    T.append(('module', 'regress_runner', [py, '-B', SIM + '/test_regress.py'], 'this program itself: a planted defect counts as found only when a test has judged the circuit'))
    T.append(('module', 'measure', [py, '-B', SIM + '/test_measure.py', str(seed)], 'the counters that the board shows are of one clock; every change of the picture counts, a still one never'))
    T.append(('module', 'probe_pmu', [py, '-B', SIM + '/test_probe_pmu.py', str(seed)], 'IPC, MIPS and pictures a second of the board: counters that go round, a reset inside the window, the scripts that read the numbers'))
    T.append(('module', 'disk_tools', [py, '-B', SIM + '/test_disk_tools.py'], 'the makers and checkers of the disk images: nothing is lost, nothing damaged is put in place, a failed check is an exit code'))
    T.append(('module', 'vhid', ['make', '-C', ROOT, 'vhid'], 'virtual keyboard and mouse: every byte, answer, movement and click as a BIOS, a DOS driver and Windows 98 read them; nothing hangs'))
    for m in ('test_win98_std', 'test_sys_m12', 'test_paging_m13', 'test_nt5'):
        for f in functions(m): T.append(('directed', f if m == 'test_win98_std' else m.split('_')[1] + f[4:], me + ['func', m, f], ''))
    for f in ('unit_tests', 'func_conformance', 'test_mode16_seg', 'test_x87_trans', 'test_protected_mode', 'diff_unicorn'):
        if f != 'test_protected_mode' or os.path.isdir(os.path.dirname(ROOT) + '/x86_graphics_reference_library/verification/80386-protected/v1'): T.append(('directed', f, [py, '-B', f'{SIM}/{f}.py'], ''))      # (its cases are not in the repository)
        else: T.append(('directed', f, [py, '-c', 'print("SKIPPED: no reference files of 86Box beside the repository")'], ''))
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
    T.append(('module', 'checkers', [py, '-B', SIM + '/test_checkers.py', '--tb', tb], 'exemptions of silicon386.py and x87_exact.py take the known difference and nothing else; nothing tested is no success'))
    T.append(('module', 'mem_share', [py, '-B', SIM + '/test_mem_share.py'], 'who gets how much of the DDR4, with the cost of changes between reads and writes: the 3D card is not slowed down, no write waits for ever'))
    T.append(('module', 'voodoo_random', [py, '-B', SIM + '/test_voodoo_random.py', '--seeds', '1:300' if full else '1:60', '--jobs', '4' if full else '2'], 'random operations on the 3D card: memory, counters, order of what follows a triangle'))
    T.append(('module', 'voodoo_card', [py, '-B', SIM + '/test_voodoo_card.py', str(seed)], 'the 3D card on its bus: queues, memory port, configuration, posted writes'))
    T.append(('directed', 'isa_sys', [py, '-B', SIM + '/test_isa_sys.py', '--tb', tb, *(['--full'] if full else [])], 'LOCK, gates, limits, restart after page faults, privileges, undefined opcodes'))
    for mode in ('sys', 'pf'): T.append(('random', f'isa_forms_{mode}', [py, '-B', SIM + '/fuzz_isa.py', '--tb', tb, '--mode', mode, '--n', '1500' if full else '40', '--seed', str(seed * 1000), '--jobs', '4' if full else '2'], 'instruction forms that the other generators never make; pf: page faults at any instruction'))
    T.append(('random', 'page_faults', [py, '-B', SIM + '/fuzz_isa.py', '--tb', tb, '--mode', 'pf', '--cat', 'all', '--n', '60' if full else '2', '--seed', str(seed * 1000), '--jobs', '4' if full else '2'], 'every random category with absent and read-only pages'))
    for mode in ('real', 'v86', 'pm16', 'pm32r3', 'limit'): T.append(   # (without the files: SKIPPED; limit has no case in the 20 files alone and says so)
        ('directed', f'silicon386_{mode}', [py, '-B', SIM + '/silicon386.py', *SILICON, '--tb', tb, '--mode', mode, '--per-file', '200' if full else '25' if mode != 'limit' else '6', '--jobs', '2'], 'results of a real 80386'))
    b = sorted(glob.glob(ROOT + '/tests/baselines/r*.json'), key=lambda p: int(re.findall(r'\d+', os.path.basename(p))[0]))
    T.append(('speed', 'probes', [py, '-B', SIM + '/run_perf_suite.py', '--tb', tb, '--mode', 'fast' if full else 'probes', '--ddr-lat', '25', '--fmax', '160', *(['--compare', b[-1], '--fail-on-regress', '2.0'] if b else [])], 'no probe slower than the last baseline'))
    T.append(('speed', 'speed_cpu', [py, '-B', SIM + '/test_speed.py', 'cpu', '--tb', tb, '--jobs', '4'], 'page walks, faults, interrupts, segment loads, ten programs: no clock more than in tests/baselines/speed.json'))
    if full: T.append(('speed', 'speed_long', [py, '-B', SIM + '/test_speed.py', 'long', '--tb', tb, '--jobs', '2'], 'two programs that take longer: bit fields, Fourier transform'))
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
    os.makedirs(OUT, exist_ok=True); t0 = time.time(); res = {}; bad = []; skipped = []; TF = OUT + '/times.json'; times = json.load(open(TF)) if os.path.exists(TF) else {}
    T = sorted(T, key=lambda t: -times.get(t[1], 60))                   # the long ones first

    def go(t):
        g, n, c, w = t; t1 = time.time()
        try: r = subprocess.run(c, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', timeout=7200); rc, o = r.returncode, r.stdout
        except subprocess.TimeoutExpired as e: rc, o = 'time is up', str(e.stdout or '')
        open(f'{OUT}/{n}.log', 'w').write(' '.join(c) + '\n' + o); return t, rc, o, time.time() - t1

    with cf.ThreadPoolExecutor(jobs) as ex:
        for f in cf.as_completed([ex.submit(go, t) for t in T]):
            (g, n, c, w), rc, o, dt = f.result(); r = res.setdefault(g, [0, 0, 0.0, '']); r[0] += rc == 0; r[1] += 1; r[2] += dt; no = rc == 0 and re.search(r'^SKIPPED: .*', o, re.M)
            if no: skipped.append(n); print(f'  SKIP {g:9s} {n:44s} {no[0][9:160]}', flush=True); r[0] -= 1; r[1] -= 1; continue
            if dt > float(r[3].split()[1] if r[3] else 0): r[3] = f'{n} {dt:.0f}'
            times[n] = round(dt, 1)
            if verbose or rc: print(f'  {"ok  " if rc == 0 else "FAIL"} {g:9s} {n:44s} {dt:5.0f} s' + ('' if rc == 0 else f'  ({rc}) {OUT}/{n}.log'), flush=True)
            if rc: bad.append(n); L = [l for l in o.strip().split('\n') if l.strip()]; print('\n'.join('         ' + l[:230] for l in ([l for l in L if re.search('FAIL|WRONG|HANG|DEADLOCK|rror|differ', l)] or L)[-6:]), flush=True)
    json.dump(times, open(TF, 'w'))
    for g, r in res.items(): print(f'  {"ok  " if r[0] == r[1] else "FAIL"} {g:9s} {r[0]}/{r[1]}   (longest: {r[3]} s)')
    return bad, skipped, time.time() - t0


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


NOT_RUN = (r"No rule to make target|nasm failed|[Cc]ouldn.t read file|missing close-brace|extra characters after close-|^invalid command name|command not found|cannot execute|cannot start|Exec format error|^dyld|"
           r"^(FileNotFoundError|PermissionError|IsADirectoryError|NotADirectoryError|SyntaxError|IndentationError|ImportError|ModuleNotFoundError|NameError|UnboundLocalError)\b")
VERDICT = (r'AssertionError|Assertion failed', r'!!! |REGRESS', r'%Error|%Fatal|ERROR|FAIL|WRONG|HANG|DEADLOCK|MISSING|\bBUG\b', r'\bwrong\b|\bdiffer|\bwant\b|\bexpected\b|[Dd]id not halt|[Pp]robe .* failed|\b[1-9]\d* errors?\b')          # the plainest first
REPORTS = r'([\w.]+\.)?(AssertionError|CalledProcessError|RuntimeError|SystemExit)\b'          # exceptions with which a test tells what it has found; any other one (KeyError ...) is its own crash


def plain(l): return re.sub(r'0x[0-9a-fA-F]+|\b[0-9a-fA-F]*\d[0-9a-fA-F]*\b|\d+', lambda m: '#' if m[0].strip('0x') else '0', l.strip())          # numbers do not matter, but whether one is 0


def judged(o, usual=''):
    """what a test that failed has said about the circuit: ('wrong', the line that says it) or ('broken', why it has said nothing). usual: what the same test prints when it passes. Such lines prove nothing ("361 different, all
    read back"), and neither do the crash of a script, a missing file, a damaged program: a planted defect is found only when a test has judged"""
    U = {plain(l) for l in usual.split('\n')}; L = []; trace = False; crash = ''
    for l in o.split('\n'):                                              # (the lines of the source that Python shows in a traceback say nothing)
        if l.startswith('Traceback (most recent call last)'): trace = True; continue
        if trace and (l.startswith(' ') or not l.strip()): continue
        if trace and not re.match(REPORTS, l): crash = crash or l
        else: L.append(l)
        trace = False
    x = next((l for l in [crash] + L if re.search(NOT_RUN, l) and plain(l) not in U), None)
    if x: return 'broken', x.strip()[:200]
    L = [(l, re.sub(r'\b(0|no) (wrong|failed|differ\w*|errors?)\b', '', l)) for l in L if plain(l) not in U and not re.match(r'\s*(guards against|=== \S+: )', l)]
    for v in VERDICT:
        for l, t in L:
            if re.search(v, t): return 'wrong', l.strip()[:200]
    return 'broken', 'ended without a verdict: ' + (crash or next((l.strip() for l in reversed(o.split('\n')) if l.strip()), 'no output'))[:150]


def evidence(o, usual=''):
    """the line of an output to show"""
    return judged(o, usual)[1][:150]


def planted(edits, read):
    """{file: text with the defect}, or what is wrong with it; read(file) gives the text without it"""
    T = {}
    for f, x, y in edits:
        if f not in T:
            try: T[f] = read(f)
            except OSError: return f'no file {f}'
        n = T[f].count(x)
        if n != 1 or x == y: return f'the text to change is there {n} times: {x[:90]}' if n != 1 else 'the change changes nothing'
        T[f] = T[f].replace(x, y)
    for f in T:
        try: f.endswith('.py') and compile(T[f], f, 'exec')
        except SyntaxError as x: return f'{f}: {x}'
    return T


def catalogue(M):
    """what is wrong with the list of the known defects itself"""
    E = [f'{n} is there {k} times' for n, k in collections.Counter(m['name'] for m in M).items() if k > 1]
    for m in M: E += [f'{m["name"]}: no {k}' for k in ('tests', 'edits', 'bug') if not m.get(k)] + [f'{m["name"]}: an edit is not [file, old text, new text]' for e in m.get('edits', []) if len(e) != 3]
    return E


REAL_TIME = 'ut5_server|card_tool'                                       # programs that talk to each other over UDP with time limits: on a busy computer they can fail without any defect
ALIVE = set()                                                           # process groups of the tests that are running
LEAVE_OUT = ('docs/', 'release/', 'synth/reports/')                     # no test reads them
NO_K62 = r'caches|muldiv|trans_|eq_|ut\d|audio_cdc|console_uart|win_post|s3_|vid_scaler|link|vhid|vid-port|card|mkcard|pins|regress_runner|disk_tools|probe_pmu|measure|mem_share|voodoo|script_names|x87_trans_rom|test_pc_chipset_std'      # tests that do not use the simulator of the core
PROGRAMS = {'tb_k62': ('sim/tb_k62', ['make', 'build'], r'rtl/|sim/[^/]+\.(cpp|h)$|Makefile$'), 'caches': ('sim/obj_caches/caches', verilate('caches_wrap', CACHES, 'caches', 'sim/obj_caches'), '|'.join(CACHES)),
            'muldiv': ('sim/obj_muldiv/muldiv', verilate('muldiv_wrap', MULDIV, 'muldiv', 'sim/obj_muldiv'), '|'.join(MULDIV)), 'trans': ('sim/obj_trans/trans', verilate('trans_wrap', TRANS, 'trans', 'sim/obj_trans', RANDOM), '|'.join(TRANS + ['sim/ut/trans_hard.h']))}
VERILATOR = '''#!%s
# verilator for the copies: not more threads than allowed; writes down that something could not be built (the test that needed it has then not said anything about the circuit)
import os, subprocess, sys
a = sys.argv[1:]; j = int(os.environ['COPY_JOBS'])
for i, x in enumerate(a[:-1]):
    if x == '-j': a[i + 1] = str(min(int(a[i + 1]) or j, j))
p = subprocess.run([%r, *a], stderr=subprocess.PIPE, text=True, errors='replace'); sys.stderr.write(p.stderr)
if p.returncode: L = p.stderr.split('\\n'); open(os.environ['COPY_BROKEN'], 'a').write('verilator: ' + next((l for l in L if 'rror' in l), ' '.join(a)[-200:]) + '\\n')
sys.exit(p.returncode != 0)
'''


def sources():
    """the files of this tree: what git knows and what is new, no results of builds"""
    F = subprocess.run(['git', 'ls-files', '-coz', '--exclude-standard'], cwd=ROOT, capture_output=True, text=True).stdout.split('\0')
    if len(F) < 2:                                                      # (a tree without git)
        for d, D, N in os.walk(ROOT): D[:] = [x for x in D if not re.fullmatch(r'\.git|\.build|\.venv|__pycache__|out|out_.*|obj_.*', x)]; F += [os.path.relpath(f'{d}/{n}', ROOT) for n in N if not re.fullmatch(r'tb_\w+|\.DS_Store', n)]
    return [f for f in F if f and not f.startswith(LEAVE_OUT) and os.path.lexists(f'{ROOT}/{f}')]


def run_in(D, c, limit, threads, usual=''):
    """a command in a copy: ('right' | 'wrong' | 'time' | 'broken', seconds, output); broken: something could not be built, a file is missing or the test has crashed: the circuit was not tested"""
    t0 = time.time(); L = D + '/.broken'; os.path.exists(L) and os.remove(L)
    p = subprocess.Popen(c, cwd=D, env={**os.environ, 'COPY_BROKEN': L, 'COPY_JOBS': str(threads)}, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', start_new_session=True); ALIVE.add(p.pid)
    def end():                                                          # (with everything that it has started)
        try: os.killpg(p.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError): pass
    try: o = p.communicate(timeout=limit)[0]; how = 'wrong' if p.returncode else 'right'
    except subprocess.TimeoutExpired: end(); o = p.communicate()[0]; how = 'time'
    finally: end(); ALIVE.discard(p.pid)
    if os.path.exists(L): how = 'broken'; o = open(L).read() + o
    elif how == 'right' and re.search(r'^SKIPPED: ', o, re.M): how = 'broken'
    elif how == 'wrong': how, x = judged(o, usual); o = x + '\n' + o if how == 'broken' else o
    return how, time.time() - t0, o


def mutants(py, only, jobs, seed):
    """Every known defect, one at a time, in a copy of the sources: the tests named in tests/mutants.json must fail. First each of these tests has to pass in an unchanged copy, with the same seed: a test that
    cannot run in the copy finds nothing, and neither does a defect that cannot be built. Both are errors. A test with a real clock that fails is run again without the defect, right behind it. A test that hangs counts when its time is up after 5 times (at least 300 s) of what it needs without the defect."""
    M = json.load(open(ROOT + '/tests/mutants.json')); M = [m for m in M if not only or re.search(only, m['name'])]
    if not M: sys.exit('no known defect with this name')
    if catalogue(M): sys.exit('tests/mutants.json: ' + '; '.join(catalogue(M)[:10]))
    os.environ['GIT_DIR'] = subprocess.run(['git', 'rev-parse', '--absolute-git-dir'], cwd=ROOT, capture_output=True, text=True).stdout.strip() or ROOT + '/.git'        # (for benches that compare with an earlier revision)
    T = os.path.realpath(tempfile.mkdtemp(prefix='mutants_')); O = T + '/original'; LOG = OUT + '/mutants'; F = sources(); shutil.rmtree(LOG, ignore_errors=True); os.makedirs(LOG); os.makedirs(T + '/bin'); os.nice(10); t0 = time.time(); par, threads = max(1, jobs // 2), min(2, jobs)
    v = shutil.which('verilator') or sys.exit('no verilator'); open(T + '/bin/verilator', 'w').write(VERILATOR % (sys.executable, v)); os.chmod(T + '/bin/verilator', 0o755); os.environ['PATH'] = T + '/bin:' + os.environ['PATH']; os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
    x = os.path.dirname(ROOT) + '/x86_graphics_reference_library'; os.path.isdir(x) and os.symlink(x, T + '/x86_graphics_reference_library')          # (results of real processors, beside the tree)

    def stop(*_):
        for p in list(ALIVE):
            try: os.killpg(p, signal.SIGKILL)
            except (ProcessLookupError, PermissionError): pass
        shutil.rmtree(T, ignore_errors=True); os._exit(1)
    signal.signal(signal.SIGTERM, stop); signal.signal(signal.SIGINT, stop); lk = threading.Lock(); known = {}; base = {}

    def commands(n, s):                                                 # the tasks with the name n and random numbers s
        with lk:
            if s not in known: known[s] = tasks('quick', py, SIM + '/tb_k62', s, 2) + soc_tasks(py)
        return [(t[1], t[2]) for t in known[s] if re.fullmatch(n, t[1])]

    def need(name, c): return {k for k, (exe, _, _) in PROGRAMS.items() if (not re.match(NO_K62, name) if k == 'tb_k62' else any(x.endswith(exe) for x in c))}
    def place(c, D): return [x if x == py else x.replace(ROOT, D) for x in c]

    def copy(D, src, need=(), edits=()):
        """all sources (real files: whatever is written there stays there), the defect, the programs that the tests need; returns what is wrong"""
        for f in F: os.makedirs(os.path.dirname(f'{D}/{f}'), exist_ok=True); shutil.copy2(f'{src}/{f}', f'{D}/{f}', follow_symlinks=False)
        if os.path.isdir(f'{ROOT}/{REF386}'): os.makedirs(os.path.dirname(f'{D}/{REF386}'), exist_ok=True); os.symlink(f'{ROOT}/{REF386}', f'{D}/{REF386}')
        X = planted(edits, lambda f: open(f'{D}/{f}').read())
        if isinstance(X, str): return X
        for f, t in X.items(): open(f'{D}/{f}', 'w').write(t)
        for k, (exe, c, files) in PROGRAMS.items():
            p = f'{D}/{exe}'; new = src != O or any(re.match(files, e[0]) for e in edits)
            if k in need: os.makedirs(os.path.dirname(p), exist_ok=True)
            if k in need and new:
                how, _, o = run_in(D, c, 3600, threads if src == O else jobs)
                if how != 'right': return f'{exe} cannot be built: {evidence(o)}'
            elif k in need: shutil.copy2(f'{O}/{exe}', p)
            elif k == 'tb_k62' and src == O: open(p, 'w').write(f'#!/bin/sh\necho "a test uses {exe}, but NO_K62 in regress.py says that it does not" >> "$COPY_BROKEN"; exit 99\n'); os.chmod(p, 0o755)

    def without(name, c):
        D = tempfile.mkdtemp(prefix=f'without_{name}_', dir=T)
        try: e = copy(D, O, need(name, c)); return ('broken', 0, e) if e else run_in(D, place(c, D), 7200, threads)
        finally: shutil.rmtree(D, ignore_errors=True)

    def unchanged(name, c):
        """the test without a defect; once for each command"""
        with lk:
            k = tuple(c); mine = k not in base
            if mine: base[k] = cf.Future()
        if mine:
            try: r = without(name, c); r = without(name, c) if r[0] == 'wrong' and re.match(REAL_TIME, name) else r; r[0] == 'right' or open(f'{LOG}/without_{name}.log', 'w').write(r[2]); base[k].set_result(r)
            except BaseException as x: base[k].set_exception(x); raise
        return base[k].result()

    def go(m):
        t0 = time.time(); D = f'{T}/{m["name"]}'; why = []; C = [commands(n, seed) for n in m['tests']]
        if not all(C): return m, None, f'no test {m["tests"][C.index([])]}', 0
        for n, c in sum(C, []):
            how, _, o = unchanged(n, c)
            if how != 'right': return m, None, f'the test {n} does not run in the copy ({how}): {evidence(o)}', 0
        try:
            e = copy(D, O, set().union(*(need(n, c) for n, c in sum(C, []))), m['edits'])
            if e: return m, None, e, time.time() - t0
            for t in m['tests']:
                hit = ''
                for i in range(m.get('repeat', 1)):                     # (a rare one: more seeds until it is found)
                    for n, c in commands(t, seed + 100 * i):
                        h0, b, usual = unchanged(n, c)
                        if h0 != 'right': return m, None, f'the test {n} does not run in the copy with the seed {seed + 100 * i} ({h0}): {evidence(usual)}', time.time() - t0
                        for _ in range(3):
                            how, dt, o = run_in(D, place(c, D), max(300, 5 * b), threads, usual)
                            if how != 'wrong' or not re.match(REAL_TIME, n) or without(n, c)[0] == 'right': break
                        else: return m, None, f'{n}: fails without the defect, too (is the computer busy?)', time.time() - t0
                        how == 'right' or open(f'{LOG}/{m["name"]}.log', 'a').write(f'=== {n}: {how}, {dt:.0f} s, without the defect {b:.0f} s\n{o}\n')
                        if how == 'broken': return m, None, f'{n}: {evidence(o, usual)}', time.time() - t0
                        if how != 'right': hit = f'{n}: ' + (evidence(o, usual) if how == 'wrong' else f'the time is up ({dt:.0f} s; without the defect {b:.0f} s): {evidence(o, usual)}'); break
                    if hit: break
                if not hit: return m, False, f'{t}: passes ({m.get("repeat", 1)} x {len(commands(t, seed))})', time.time() - t0
                why.append(hit)
            return m, True, ' | '.join(why), time.time() - t0
        finally: shutil.rmtree(D, ignore_errors=True)

    try:
        C = {(n, tuple(c)) for m in M for t in m['tests'] for n, c in commands(t, seed)}; print(f'=== {len(M)} known defects, {len(C)} tests, {par} at a time, seed {seed} ===', flush=True)
        e = copy(O, ROOT, set().union(*(need(n, c) for n, c in C)))
        if e: sys.exit('the unchanged sources: ' + e)
        with cf.ThreadPoolExecutor(par) as ex:
            R = {n: r for (n, c), r in zip(sorted(C), ex.map(lambda x: unchanged(x[0], list(x[1])), sorted(C)))}; no = {n: r for n, r in R.items() if r[0] != 'right'}
            for n, r in no.items(): print(f'  ERROR     the test {n} does not run in the copy ({r[0]}): {evidence(r[2])}', flush=True)
            print(f'  {len(R) - len(no)}/{len(R)} of the tests pass without a defect ({time.time() - t0:.0f} s; longest: {", ".join(f"{n} {r[1]:.0f}" for n, r in sorted(R.items(), key=lambda x: -x[1][1])[:4])} s)', flush=True); N = {True: 0, False: 0, None: 0}
            for f in cf.as_completed([ex.submit(go, m) for m in M]): m, ok, t, dt = f.result(); N[ok] += 1; print(f'  {"found    " if ok else "ERROR    " if ok is None else "NOT FOUND"} {m["name"]:34s} {t[:260]}  ({dt:.0f} s)', flush=True)
        print(f'=== {N[True]}/{len(M)} known defects are found by their tests' + (f', {N[False]} are not' if N[False] else '') + (f', {N[None]} errors: nothing is known about these' if N[None] else '') + f' ({time.time() - t0:.0f} s, {LOG}) ==='); return N[False] + N[None] > 0                  # (not the number: 256 errors would be exit code 0)
    finally: shutil.rmtree(T, ignore_errors=True)


def main():
    if '--one' in sys.argv:
        i = sys.argv.index('--one'); tb = sys.argv[sys.argv.index('--tb') + 1] if '--tb' in sys.argv[:i] else SIM + '/tb_k62'; sys.exit(one(sys.argv[i + 1:], tb))
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); ap.add_argument('tier', nargs='?', default='quick', choices=['quick', 'full', 'soc', 'mutants'])
    ap.add_argument('--only', help='only tasks (or mutants) whose name matches'); ap.add_argument('--list', action='store_true'); ap.add_argument('--jobs', type=int, default=max(2, (os.cpu_count() or 8) // 2)); ap.add_argument('--seed', type=int, default=int(time.strftime('%y%j'))); ap.add_argument('--tb', default=SIM + '/tb_k62'); ap.add_argument('--no-build', action='store_true'); ap.add_argument('-v', action='store_true', help='one line for every task')
    a = ap.parse_args()
    if a.tier == 'mutants' and a.list:                                  # (before anything is made or cleared)
        M = [m for m in json.load(open(ROOT + '/tests/mutants.json')) if not a.only or re.search(a.only, m['name'])]; print('\n'.join(f'{m["name"]:46s} {", ".join(m["tests"]):34s} {m["bug"][:120]}' for m in M)); E = catalogue(M); sys.exit('; '.join(E) if E else None if M else 'no known defect with this name')
    py = python()
    if a.tier == 'mutants': sys.exit(mutants(py, a.only, a.jobs, a.seed))
    T = soc_tasks(py) if a.tier == 'soc' else tasks(a.tier, py, a.tb, a.seed, a.jobs)
    if a.only: T = [t for t in T if re.search(a.only, t[1]) or re.search(a.only, t[0])]
    if not T: sys.exit(f'no task with the name {a.only}')
    if a.list: print('\n'.join(f'{g:9s} {n:44s} {w}' for g, n, c, w in T)); return
    print(f'=== regression ({a.tier}): {len(T)} tasks, {a.jobs} at a time, seed {a.seed} ===', flush=True)
    if not a.no_build: build(py, a.tb, a.jobs, a.tier == 'soc')
    bad, skipped, dt = run(T, a.jobs, a.v); n = len(T) - len(skipped)
    if not n: sys.exit('=== NOTHING WAS TESTED: ' + ', '.join(skipped) + ' ===')
    print(f'=== REGRESSION {"FAILED: " + ", ".join(bad[:12]) if bad else "PASSED"} ({n - len(bad)}/{n} tasks{f", {len(skipped)} SKIPPED: " + ", ".join(skipped) if skipped else ""}, {dt:.0f} s, seed {a.seed}) ==='); sys.exit(bool(bad))


if __name__ == '__main__':
    main()
