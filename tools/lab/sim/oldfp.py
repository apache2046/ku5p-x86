"""oldfp.py prep | run <tb_k62> [<tb_k62> ...] [only=text] [jobs=n]: floating point code of old compilers on the RTL: the 24 kernels of the Livermore loops (LIVECOD.EXE, double precision,
long vectors) and the sections N1..N8 of Whetstone (WHETDCD.EXE double, WHETCOD.EXE single precision), the original machine code of Watcom C 10.5. prep: the programs run under Unicorn
(lerun.py) until a kernel begins, memory and registers go into a flat image with a small frame that repeats the kernel; expected results from Unicorn. run: clocks of each kernel,
MFLOPS or million operations a second at MHZ, results compared (all data of the program). The programs: LAB/dl_bench/longbottom/DOSTESTS; images: LAB/oldfp"""
import concurrent.futures as cf, json, math, os, re, struct, subprocess, sys, zlib
import labpath
MHZ = 164.4; EXE = labpath.LAB + '/dl_bench/longbottom/DOSTESTS/'; D = labpath.LAB + '/oldfp'; REG = ['EAX', 'ECX', 'EDX', 'EBX', 'EBP', 'ESI', 'EDI']
X100 = 10; WH = [n * X100 for n in (1920, 1344, 1035, 3150, 832, 5394, 1848, 372)]     # Whetstone with this parameter: operations of the sections as the program counts them

# Results that Unicorn has wrong (FSIN, FCOS, FPATAN, F2XM1, FYL2X only in the double precision of the host): compared between the simulators only
APPROX = {'WD': (0x1116F4, 0x111724, 0x11173C)}

FRAME = """    bits 32
    org 0x10000
    call run
    ret
    align 16, nop
    mov esp, 0x90000
    fninit
    fldcw [cw]
    mov dword [n], {warm}
    call run
    mov dword [n], {meas}
    call 0x10000
    hlt
    align 16, nop
  run:
    mov [sesp], esp
  again:
{regs}
    mov esp, {esp:#x}
    jmp {start:#x}
    align 16, nop
  done:
    dec dword [n]
    jnz again
    mov esp, [sesp]
    ret
    align 16, nop
  tim:                                  ; stands for the clock of the program: time stamps in a list
    push edx
    push ecx
    rdtsc
    mov ecx, [tp]
    mov [ecx], eax
    add dword [tp], 4
    pop ecx
    pop edx
    xor eax, eax
    ret
    align 16
  n: dd 0
  sesp: dd 0
  tp: dd 0x20000
  cw: dw {cw:#x}, 0
  dd done, tim, tp                      ; (the last 12 bytes: addresses for the tool)
"""


def jmp(at, to): return b'\xE9' + struct.pack('<i', to - (at + 5))


def image(name, p, start, end, warm, meas, tim=None):
    """frame + memory of the program, patched so that it comes back; expected results"""
    import unicorn as U, unicorn.x86_const as X
    r = {k: p.r(k) for k in REG}; a = p.obj[0][0]; dobj = p.obj[-1]; top = (dobj[0] + dobj[1] + 0xFFF) & ~0xFFF; mem = bytearray(p.u.mem_read(a, top - a)); dn = (dobj[1] + 3) // 4
    if tim: dn = (p.r('ESP') - 0x400 - dobj[0]) // 4             # (the time stamps go into variables on the stack)
    s = FRAME.format(warm=warm, meas=meas, regs='\n'.join(f'    mov {k.lower()}, {v:#x}' for k, v in r.items()), esp=p.r('ESP'), start=start, cw=p.u.reg_read(X.UC_X86_REG_FPCW))
    f = f'{D}/{name}'; open(f + '.asm', 'w').write(s); subprocess.run(['nasm', '-f', 'bin', f + '.asm', '-o', f + '.bin'], check=True)
    b = open(f + '.bin', 'rb').read(); lab = dict(zip(('done', 'tim', 'tp'), struct.unpack('<3I', b[-12:])))
    for e in ([end] if isinstance(end, int) else end): mem[e - a:e - a + 5] = jmp(e, lab['done'])
    if tim: mem[tim - a:tim - a + 5] = jmp(tim, lab['tim'])
    open(f + '.mem', 'wb').write(mem)
    u = U.Uc(U.UC_ARCH_X86, U.UC_MODE_32); u.mem_map(0, 0x1000000); u.mem_write(0x10000, b); u.mem_write(a, bytes(mem)); st = {'on': 0, 'n': 0, 'f': 0}

    def code(uc, ad, size, _):
        if ad == 0x10000: st['on'] = 1
        elif ad == 0x10005: st['on'] = 0
        if st['on']:
            st['n'] += 1; o = uc.mem_read(ad, 2)
            if o[0] in (0xD8, 0xDC, 0xDE) and (o[1] >> 3 & 7) not in (2, 3): st['f'] += 1
    u.hook_add(U.UC_HOOK_CODE, code, begin=0x10000, end=top);
    try: u.emu_start(0x10010, 0xFFFFF0)
    except U.UcError as e: print(name, 'Unicorn:', e, hex(u.reg_read(X.UC_X86_REG_EIP)))
    open(f + '.exp', 'wb').write(u.mem_read(dobj[0], 4 * dn))
    return {'name': name, 'org': a, 'dat': dobj[0], 'insns': st['n'], 'flops': st['f'], 'meas': meas, 'n_time': (struct.unpack('<I', u.mem_read(lab['tp'], 4))[0] - 0x20000) // 4}


def prep():
    import unicorn as U, unicorn.x86_const as X, lerun
    os.makedirs(D, exist_ok=True); L = []
    # Livermore: a call before each kernel (its number in EAX), a call at the end of each pass; [n] = number of passes
    p = lerun.Prog(EXE + 'LIVECOD.EXE', 'N'); beg, fin, passes = 0x1045D4, 0x102C7C, 0x1A0C18; a, n = p.obj[0][0], p.obj[0][1]; code = bytes(p.u.mem_read(a, n))
    calls = lambda t: [a + i for i in range(n - 5) if code[i] == 0xE8 and struct.unpack_from('<i', code, i + 1)[0] == t - (a + i + 5)]
    B, E = calls(beg), [x for x in calls(fin)]; assert len(B) == 24, len(B); st = {'k': 0}

    def tick(u, no, _): p.t += 3.0 * (no == 0x21 and (p.r('EAX') >> 8 & 255) == 0x2C)
    p.u.hook_add(U.UC_HOOK_INTR, tick)

    def at(u, ad, size, _):
        if ad - 5 in B and st['k'] < 24 and B.index(ad - 5) == st['k']:
            st['k'] += 1; k = st['k']; ends = [x for x in E if ad < x and (k == 24 or x < B[k])]; u.mem_write(passes, struct.pack('<I', 1)); L.append(image(f'L{k:02d}', p, ad, ends[-1:], 2, 2)); print(L[-1], flush=True)
        if st['k'] == 24 and ad - 5 in B and B.index(ad - 5) != 23: p.stop = 'done'; u.emu_stop()
    for b in B: p.u.hook_add(U.UC_HOOK_CODE, at, begin=b + 5, end=b + 5)
    print(p.run())
    # Whetstone: the function whetstones(xtra, x100, calibrate) once; the clock of the program is the stub
    for exe, nm in (('WHETDCD.EXE', 'WD'), ('WHETCOD.EXE', 'WS')):
        p = lerun.Prog(EXE + exe, 'N'); a, n = p.obj[0][0], p.obj[0][1]; code = bytes(p.u.mem_read(a, n)); st = {}
        tim = next(a + i for i in range(n) if code[i:i + 1] == b'\xE8' and sum(1 for j in range(0x800, 0x1300) if code[j] == 0xE8 and struct.unpack_from('<i', code, j + 1)[0] + j + 5 == struct.unpack_from('<i', code, i + 1)[0] + i + 5) >= 16)
        tim = tim + 5 + struct.unpack_from('<i', code, tim - a + 1)[0]
        first = min(a + j for j in range(0x100, 0x1300) if code[j] == 0xE8 and struct.unpack_from('<i', code, j + 1)[0] + a + j + 5 == tim); ent = a + code.rfind(b'\x51\x56\x57\x55\x89\xE5', 0, first - a)      # the function: push ecx, esi, edi, ebp; mov ebp, esp

        def at2(u, ad, size, _):
            print(nm, 'entry', hex(ad), {k: p.r(k) for k in ('EAX', 'EDX', 'EBX', 'ECX')}, 'clock', hex(tim)); p.w('EDX', X100)
            L.append(whet(nm, p, ad, tim)); print(L[-1]); p.stop = 'done'; u.emu_stop()
        p.u.hook_add(U.UC_HOOK_CODE, at2, begin=ent, end=ent); p.u.hook_add(U.UC_HOOK_INTR, lambda u, no, _: setattr(p, 't', p.t + 3.0)); print(nm, hex(ent), hex(tim), p.run())
    json.dump(L, open(D + '/list.json', 'w'), indent=1)


def whet(nm, p, ent, tim):
    """the function returns with RET: the return address is a jump back into the frame, at the end of its data object"""
    d = p.obj[-1]; tr = (d[0] + d[1] + 0xFFF & ~0xFFF) - 16; p.u.mem_write(p.r('ESP'), struct.pack('<I', tr)); return image(nm, p, ent, tr, 1, 1, tim)


def one(tb, e):
    f = f'{D}/{e["name"]}'; w = e['name'][0] == 'W'
    c = ['nice', '-n', '15', tb, '--bin', f + '.bin', '--load', '10000', '--entry', '10010', '--extra', f'{e["org"]:x}:{f}.mem', '--ddr-lat', '25', '--max-cycles', '60000000']; x = open(f + '.exp', 'rb').read(); c += ['--dump-mem', f'{e["dat"]:x}:{len(x)}'] + (['--dump-mem2', f'20000:{4 * e["n_time"]}'] if w else [])
    o = subprocess.run(c, capture_output=True, text=True).stdout; k = re.search(r'KERNEL CYCLES=(\d+) INSNS=(\d+)', o)
    if not k or 'STATUS=HALT' not in o: return None, o[:300]
    y = bytearray.fromhex(re.search(r'MEM %08x:([ \w]*)' % e['dat'], o)[1].replace(' ', '')); r = {'clk': int(k[1]) / e['meas'], 'sum': zlib.crc32(y)}
    for q in APPROX.get(e['name'], ()): q -= e['dat']; y[q:q + 4] = x[q:q + 4]
    r['ok'] = x == y
    if x != y: r['at'] = next(i for i in range(len(x)) if x[i] != y[i])
    if w:
        t = bytes.fromhex(re.search(r'MEM 00020000:([ \w]*)', o)[1].replace(' ', '')); t = struct.unpack(f'<{len(t) // 4}I', t); t = t[len(t) // 2:]; r['sec'] = [(t[2 * i + 1] - t[2 * i]) & 0xFFFFFFFF for i in range(8)]
    return r, ''


def geo(x):
    x = [v for v in x if v]                          # (kernel 24 only compares)
    return math.exp(sum(math.log(v) for v in x) / len(x))


def run(a):
    only = next((x[5:] for x in a if x.startswith('only=')), ''); jobs = int(next((x[5:] for x in a if x.startswith('jobs=')), '3')); T = [os.path.abspath(x) for x in a if '=' not in x]; L = [e for e in json.load(open(D + '/list.json')) if re.search(only, e['name'])]; bad = 0
    with cf.ThreadPoolExecutor(jobs) as ex: R = dict(zip([(t, e['name']) for e in L for t in T], ex.map(lambda x: one(*x), [(t, e) for e in L for t in T])))
    print(f'{"":26s}' + ''.join(f'{os.path.basename(t)[:14]:>17s}' for t in T) + '   (clocks for one pass; MFLOPS or million operations a second at %.1f MHz)' % MHZ); G = {t: [] for t in T}
    for e in L:
        for t in T:
            r, m = R[t, e['name']]
            if r is None or not r['ok']: bad += 1; print('!!!', os.path.basename(t), e['name'], f'WRONG RESULTS, first at {e["dat"] + r["at"]:x}' if r else 'no result: ' + m)
        if any(R[t, e['name']][0] is None for t in T): continue
        if len({R[t, e['name']][0]['sum'] for t in T}) > 1: bad += 1; print('!!!', e['name'], 'the simulators have different results')
        if e['name'][0] == 'L':
            s = f'Livermore {e["name"][1:]}'
            for t in T: c = R[t, e['name']][0]['clk']; q = e['flops'] / e['meas'] / c * MHZ; G[t].append(q); s += f'{c:10.0f} {q:6.1f}'.rjust(17) if len(s) > 25 else f'{"":14s}{c:10.0f} {q:6.1f}'
            print(s)
        else:
            for i in range(8):
                s = f'Whetstone {"double" if e["name"] == "WD" else "single"} N{i + 1}'.ljust(26)
                for t in T: c = R[t, e['name']][0]['sec'][i]; s += f'{c:10d} {WH[i] / c * MHZ:6.1f}'
                print(s)
            tot = {t: sum(R[t, e['name']][0]['sec'][1:]) + R[t, e['name']][0]['sec'][0] // 10 for t in T}          # (N1 is repeated ten times)
            print(f'  ... all sections'.ljust(26) + ''.join(f'{tot[t]:10d} {X100 * 1e5 / tot[t] * MHZ:6.1f}' for t in T) + '   MWIPS')
    if G[T[0]]: print('Livermore, geometric mean '.ljust(26) + ''.join(f'{"":10s} {geo(G[t]):6.1f}' for t in T) + '   MFLOPS')
    print(f'results: {len(L) * len(T) - bad} of {len(L) * len(T)} right'); return bad


if __name__ == '__main__': prep() if sys.argv[1] == 'prep' else sys.exit(bool(run(sys.argv[2:])))
