"""q2rec.py: every picture of Quake II's timedemo q2demo1 at 640x480 (software renderer) in QEMU -> vid/ref/q2demo640.npy (RGB565), the reference for the board's pictures (q2match.py)"""
import os, signal, subprocess, sys, time
from ku import *
import vmdos
I = S + '/ck/q2ref.img'; vmdos.I = I; E = dict(os.environ, MTOOLS_SKIP_CHECK='1')
for l in subprocess.run(['ps', '-Ao', 'pid=,command='], capture_output=True, text=True).stdout.split('\n'):
    p, _, c = l.strip().partition(' ')
    if c.startswith('qemu-system-i386 -name q2r '): os.kill(int(p), signal.SIGTERM); time.sleep(1)
open(S + '/ck/Q2ONE.BAT', 'w').write('@echo off\r\ncd quake2\r\ncopy baseq2\\bench.cfg baseq2\\config.cfg > nul\r\nquake2.exe +set vid_ref soft +set vid_fullscreen 1 +set sw_mode 3 +set s_initsound 0 +set cd_nocd 1 +t2\r\n')
r = subprocess.run(['mcopy', '-D', 'o', '-i', I + '@@314572800', S + '/ck/Q2ONE.BAT', '::/ERAG/Q2ONE.BAT'], env=E, capture_output=True, text=True); print(r.stdout, r.stderr)
q = vmdos.dosbox('q2r'); q.type('d:\ncd \\erag\nq2one\n'); q.__dict__.clear(); del q; time.sleep(1)
r = subprocess.run([PY, '-B', S + '/vid/qstep.py', '/tmp/q_q2r.sock', S + '/vid/ref/q2demo640.npy', '25', '1500', '1', '1', '640x480'], capture_output=True, text=True); print(r.stdout[-400:], r.stderr[-600:])
vm_quit('q2r')
