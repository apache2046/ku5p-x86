"""ku.py: helper library; every step of the work is a small script that imports this and is started with one plain command"""
import labpath
import os, sys, time, subprocess, re, glob
S = labpath.LAB
W = labpath.W
O = os.path.dirname(W) + '/ku5p-x86'                   # the original, only read
PY = S + '/venv/bin/python'
SH = S + '/board/sh.png'
DOFF = 314572800                                       # start of partition D: in the Win98 images
os.environ['MTOOLS_SKIP_CHECK'] = '1'
os.environ['PATH'] = S + '/venv/bin:/opt/homebrew/bin:' + os.environ['PATH']
for _p in (W + '/sim', S + '/board', S + '/qemu'): sys.path.insert(0, _p)


def sh(*c, cwd=None, timeout=600, env=None, check=False):
    """run one program and return its output (stdout and stderr together)"""
    r = subprocess.run([str(x) for x in c], cwd=cwd, timeout=timeout, env={**os.environ, **(env or {})}, stdin=subprocess.DEVNULL,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace')
    if check and r.returncode: raise SystemExit(f'{" ".join(map(str, c))[:200]}: exit {r.returncode}\n{r.stdout[-3000:]}')
    return r.stdout


def bg(log, *c, cwd=None, env=None):
    """start a program that keeps running after this script ends"""
    return subprocess.Popen([str(x) for x in c], cwd=cwd, env={**os.environ, **(env or {})}, stdin=subprocess.DEVNULL,
                            stdout=open(log, 'w'), stderr=subprocess.STDOUT, start_new_session=True).pid


def tail(f, n=1, w=200):
    try: t = open(f, errors='replace').read().rstrip('\n').split('\n')[-n:]
    except OSError as e: return f'({e.strerror}: {f})'
    return '\n'.join(x[:w] for x in t)


def ps(pat):
    out = []
    for l in sh('ps', '-Ao', 'pid=,pcpu=,etime=,command=').split('\n'):
        p = l.split(None, 3)
        if len(p) == 4 and re.search(pat, p[3]) and int(p[0]) != os.getpid(): out.append((int(p[0]), float(p[1]), p[2], p[3]))
    return out


def kill(pat, sig=15):
    l = ps(pat)
    for p in l:
        try: os.kill(p[0], sig)
        except OSError: pass
    return len(l)


def vm(name):
    from qctl import Q
    return Q(f'/tmp/q_{name}.sock')


def vm_quit(name):
    try: vm(name).q('quit')
    except Exception: pass
    time.sleep(1)


def vm_start(img, name, vga='cirrus', extra=(), snap=True, cpu='pentium2,-apic'):
    return bg(f'/tmp/q_{name}.log', 'qemu-system-i386', '-name', name, '-cpu', cpu, *extra, '-m', '128', '-drive', f'file={img},format=raw,if=ide',
              *(['-snapshot'] if snap else []), '-vga', vga, '-audiodev', 'none,id=snd0', '-device', 'sb16,audiodev=snd0,irq=5,dma=1,dma16=5,iobase=0x220',
              '-nic', 'none', '-display', 'none', '-qmp', f'unix:/tmp/q_{name}.sock,server,nowait', cwd=S + '/qemu')


def sheet(files, out=SH, cols=3, size=(400, 300)):
    from PIL import Image
    im = Image.new('RGB', (cols * size[0], size[1] * max(1, -(-len(files) // cols))))
    for i, f in enumerate(files):
        try: im.paste(Image.open(f).convert('RGB').resize(size), ((i % cols) * size[0], (i // cols) * size[1]))
        except Exception as e: print(f, repr(e)[:100])
    im.save(out)


def mcopy(img, src, dst, off=DOFF):
    """copy files into the D: partition of an image (guest must be off)"""
    src = [src] if isinstance(src, str) else src
    return sh('mcopy', '-o', '-s', '-i', f'{img}@@{off}', *src, dst, check=True)


def grep(pat, f, w=200):
    try: return [l.rstrip('\n')[:w] for l in open(f, errors='replace') if re.search(pat, l)]
    except OSError: return []
