"""vdall.py <bitstream> <tag> [ut,unreal,gdi]: a bitstream with the Voodoo on the board: GDI pixel check, Unreal Tournament (demo, twice) and Unreal (time demo, two laps) with Glide, pictures every few seconds
(board/vdall_<tag>_ut_NN.png, ..._un_NN.png; a sheet of each), profile and counters. Report: voodoo/vdall_<tag>.txt"""
import glob, os, re, subprocess, sys, threading, time
import labpath; labpath.cd('board'); sys.path[:0] = ['.', labpath.W + '/tools/lab/board']
bit, tag = os.path.abspath(sys.argv[1]) if not os.path.isabs(sys.argv[1]) else sys.argv[1], sys.argv[2]; what = sys.argv[3].split(',') if len(sys.argv) > 3 else ['ut', 'gdi', 'unreal']
PY = [labpath.LAB + '/venv/bin/python', '-B']; X = labpath.W + '/tools/lab/board/'; REP = open(f'{labpath.LAB}/voodoo/vdall_{tag}.txt', 'a')
def say(*a): t = time.strftime('%H:%M:%S ') + ' '.join(map(str, a)); print(t, flush=True); REP.write(t + '\n'); REP.flush()
def sh(*a, lim=900):
    try: r = subprocess.run(list(a), capture_output=True, text=True, timeout=lim); return (r.stdout + r.stderr).strip()
    except subprocess.TimeoutExpired: return f'time is up after {lim} s'
def boot(img):
    say('down:', sh(*PY, X + 'down.py', 'noexit', lim=200).split('\n')[-1][:120]); say('start:', *sh(*PY, X + 'start.py', bit, '--image', f'img/{img}', '--fresh', lim=600).split('\n')[-3:]); time.sleep(12)
from PIL import Image
def sheet(pat, out, cols=4):
    F = sorted(glob.glob(pat)); I = [Image.open(f).convert('RGB').resize((400, 300)) for f in F[:16]]
    if I:
        s = Image.new('RGB', (400 * cols, 300 * -(-len(I) // cols)))
        for i, im in enumerate(I): s.paste(im, (400 * (i % cols), 300 * (i // cols)))
        s.save(out); say(len(F), 'pictures,', out)
if 'ut' in what or 'gdi' in what:
    boot('vd_games_d.img')
    if 'gdi' in what: say('GDI:\n' + sh(*PY, X + 'firstcheck.py', tag, 'gdi16,gdi6416', lim=400)[-1200:])
if 'ut' in what:
    import run
    from bd import B
    from gfile import Guest
    b = B(); res = lambda: [x for x in re.findall(r'(\d+) frames rendered in ([\d.]+) seconds\. Min ([\d.]+) Max ([\d.]+) Avg ([\d.]+)', Guest().read('UT/SYSTEM/UNREALTOURNAMENT.LOG').decode('latin1')) if int(x[0]) > 200]
    for k in range(3):                      # 1: pictures; 2: profile and counters; 3: neither (the number that counts, with 1)
        run.start('command /c d:\\utglben.bat 400', b); time.sleep(24)
        for i in range(60):
            if b.snap('vd_x.png')[0] in ('640', '512'): break
            time.sleep(0.7)
        t0 = time.time()
        if k == 0:
            for i in range(12): b.snap(f'vdall_{tag}_ut_{i:02d}.png'); time.sleep(max(0, t0 + 2.5 * (i + 1) - time.time()))
        elif k == 1: say('profile:\n' + '\n'.join('   ' + l[:170] for l in sh(*PY, X + 'prof.py', '12', f'{labpath.LAB}/voodoo/{tag}_ut.npy', '40', lim=200).split('\n')[:44])); say('counters:\n' + sh(*PY, labpath.W + '/tools/ku5_jtag_probe.py', '--pmu', '4', lim=60)[:2500])
        time.sleep(max(0, 44 - (time.time() - t0))); b.key('Tab'); time.sleep(0.6); b.type('exit\n', 0.03); time.sleep(9); r = res(); say(f'UT run {k + 1}:', r[-1] if r else 'NO RESULT')
        for i in range(20):
            if b.snap('vd_x.png') == ('800', '600'): break
            time.sleep(1.5)
    sheet(f'vdall_{tag}_ut_??.png', f'vdall_{tag}_ut.png')
if 'unreal' in what:
    boot('vd_games_a.img'); stop = threading.Event()
    p = subprocess.Popen([*PY, X + 'unreal.py', tag, '2', 'ini=unrealgl.ini'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True); o = p.communicate(timeout=600)[0]; say('Unreal:\n' + o[-2500:])
say('END')
