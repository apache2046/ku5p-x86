"""apps2.py <tag>: runs D:\\APPS.BAT (Winamp, MPlayer, mpeg2dec, LAME, Xvid, Crafty, Prime95, MMX speed test, VirtualDub), waits for its log, reads the result files from the guest's disk and compares every checksum
with the reference from QEMU (apps/<name>/ref/mmx_*). Result: res64/<tag>_apps.txt"""
import os, labpath; labpath.cd('board')
import glob, re, sys, time
import dosbox, gfile
from bd import B
tag = sys.argv[1]; b = B(); A = '../apps'; OUT = open(f'res64/{tag}_apps.txt', 'w', buffering=1); late0 = open('server_run.log').read().count('[LATE]')
def say(*a): s = ' '.join(map(str, a)); print(s, flush=True); OUT.write(s + '\n')
def rd(f):
    try: return gfile.Guest().read(f).decode('latin1')
    except (FileNotFoundError, KeyError): return ''
if not dosbox.open_box(b): sys.exit('no DOS box')
tok = dosbox.mark(b, 'winamp'); b.type('cd \\\ncls\napps\n', 0.03); t0 = time.time(); seen = ''; tl = t0; n = 0
while time.time() - t0 < 5000:
    time.sleep(10); t = rd('APPSLOG.TXT')
    if t != seen:
        for l in t[len(seen) if t.startswith(seen) else 0:].split('\n'):
            if l.strip(): say(f'{time.time() - t0:6.0f} s  {l.strip()}')
        seen = t; tl = time.time(); b.snap(f'frames/apps_{tag}_{n}.png'); n += 1
    if '===== finished' in t: break
    if time.time() - tl > 1500: say('NO PROGRESS for 1500 s'); break
b.snap(f'frames/apps_{tag}_end.png')
if not dosbox.marked('winamp', tok): say('OLD RESULTS: the commands have not arrived')
F = {'winamp': ['WINAMP/RESULT.TXT'], 'mpeg2dec': ['MPEG2DEC/RESULT.TXT'], 'xvid': ['XVID/RESULT.TXT', 'XVID/XB0.TXT'], 'vdub': ['VDUB/RESULT.TXT'], 'lame': ['LAME/RESULT.TXT'], 'crafty': ['CRAFTY/RESULT.TXT'], 'prime95': ['PRIME95/RESULT.TXT', 'PRIME95/LL.TXT', 'PRIME95/SELFTEST.TXT'],
     'mplayer': ['MPLAYER/RESULT.TXT', 'MPLAYER/MD5.LOG'], 'dosbench': ['DOSBENCH/MMXSPEED/MMXRES.TXT']}
c = lambda x: dict(re.findall(r'(\S+)\s+size \d+\s+crc32 ([0-9a-f]{8})', x)); ok = tot = 0
for n, fs in F.items():
    for f in fs:
        t = rd(f)
        if not t: say(f'{n}: {f} is not there'); continue
        r = ''.join(open(m, errors='replace').read() for m in glob.glob(f'{A}/{n}/ref/mmx_{f.split("/")[-1]}')); a, q = c(t), c(r); bad = [k for k in a if q.get(k.split(chr(92))[-1], q.get(k)) != a[k]]; tot += len(a); ok += len(a) - len(bad)
        say(f'=== {n} {f}: {len(a)} checksums, different from the reference: {bad or "none"}' + (f', missing: {sorted(set(q) - set(a))}' if set(q) - set(a) else ''))
        for l in t.split('\n'):
            if re.search(r'elapsed|decode ms|fps|BENCHMARK|nodes|time|error|x real|MB/s|MOPS|passed|Total', l, re.I): say('   ' + l.rstrip()[:150])
say(f'{ok} of {tot} checksums right; late answers of the disk server: {open("server_run.log").read().count("[LATE]") - late0}')
