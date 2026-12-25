"""x87sum.py [n=10000] [tb=<tb_k62>] [board]: checksums over n operations of each kind (tests/dos/x87sum.asm) in the RTL simulator, written to LAB/x87sum_<n>.txt; with 'board' the same program runs in a DOS box
of Windows on the board, and the sums are compared: a difference is a unit that the synthesis changed, or one that misses its timing (start.py <bit> --image img/lab.img --put ../guest/X87SUM.COM X87SUM.COM)"""
import os, re, struct, subprocess, sys, tempfile, time
import labpath
O = dict(a.split('=', 1) for a in sys.argv[1:] if '=' in a); n = int(O.get('n', 10000)); W, L = labpath.W, labpath.LAB; tb = O.get('tb', W + '/.build/wt/int/sim/tb_k62'); ref = f'{L}/x87sum_{n}.txt'; src = W + '/tests/dos/x87sum.asm'
NAMES = re.search(r'^optab: DP (.*)$', open(src).read(), re.M)[1].replace('op_', '').split(', ')
def nasm(*a): subprocess.run(['nasm', '-f', 'bin', f'-DN={n}', *a], check=True)
if 'board' not in sys.argv or not os.path.exists(ref):
    with tempfile.TemporaryDirectory() as d:
        nasm('-DFLAT', src, '-o', d + '/f'); b = open(d + '/f', 'rb').read(); s, k = struct.unpack_from('<II', b, 16); t0 = time.time()
        o = subprocess.run(['nice', '-n', '8', tb, '--bin', d + '/f', '--load', '100000', '--entry', '100000', '--esp', '90000', '--max-cycles', str(n * k * 3000), '--ddr-lat', '25', '--dump-mem', f'{s:x}:{4 * k}'], capture_output=True, text=True).stdout
    assert 'STATUS=HALT' in o, o[-600:]; m = bytes.fromhex(re.search(r'MEM [0-9a-f]+:(.*)', o)[1].replace(' ', '')); S = [f'{x:08X}' for x in struct.unpack(f'<{k}I', m)]; open(ref, 'w').write(' '.join(S)); print(f'simulator ({time.time() - t0:.0f} s):', ' '.join(S))
S = open(ref).read().split()
if 'board' in sys.argv:
    os.makedirs(L + '/guest', exist_ok=True); nasm(src, '-o', L + '/guest/X87SUM.COM'); labpath.cd('board'); sys.path.insert(0, '.')
    import dosbox
    from bd import B
    from gfile import Guest
    b = B(); assert dosbox.open_box(b), 'no DOS box'
    assert any(x[0] == 'X87SUM.COM' for x in Guest().ls('/')), 'put it on the disk first: start.py ... --put LAB/guest/X87SUM.COM X87SUM.COM'
    b.type('cd \\\ndel x87sum.txt\nx87sum > x87sum.txt\necho end>> x87sum.txt\n', 0.03); t0 = time.time(); t = ''
    while time.time() - t0 < 60 + n // 200:
        time.sleep(2)
        try: t = Guest().read('X87SUM.TXT').decode('latin1')
        except Exception: continue
        if 'end' in t: break
    X = re.findall(r'[0-9A-F]{8}', t); bad = [k for k, x, y in zip(NAMES, X, S) if x != y]; ok = len(X) == len(S) and not bad
    print(f'board: {len(X)} sums of {n} operations each;', 'ALL EQUAL to the RTL' if ok else f'DIFFERENT: {bad or t[-200:]}'); sys.exit(not ok)
