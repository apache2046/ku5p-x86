"""c3_vm.py prep ut|un | run ut|un SECONDS FIRST GAP COUNT: the game with the plain Glide (c3_build.py) in QEMU, own clones in cpu3d/vm; COUNT checkpoints (ring 3, any program address) from FIRST seconds after the start of the batch file, every GAP seconds -> ck/v3/<name>_<k>.ram/.regs"""
import os, subprocess, sys, time
import labpath
sys.path.insert(0, labpath.W + '/tools/lab/board'); sys.path.insert(0, labpath.W + '/sim')
import gtrace_vm as v, qbd, qemu_ckpt as qc
L = labpath.LAB; V = L + '/cpu3d/vm'; os.makedirs(V, exist_ok=True); C = L + '/ck/v3'; os.makedirs(C, exist_ok=True)
a = sys.argv[1:]; n = a[1]; G = {'ut': ('regedit /s d:\\reg\\UT.reg\r\n', '\\UT\\SYSTEM', 'unrealtournament.exe ini=utgl.ini exec=kubench.txt'), 'un': ('', '\\UNREAL\\SYSTEM', 'unreal.exe unreal.unr ini=unrealgl.ini')}[n]
os.environ['QEMU_NICE'] = '8'
if a[0] == 'prep':
    f = f'{V}/{n}.img'; os.path.exists(f) and os.remove(f); subprocess.run(['cp', '-c', f'{L}/voodoo/trace/vm/{n}.img', f], check=True); v.V = qbd.V = V
    v.m('mdel', '-i', f'{f}@@{v.D}', '::/GTRACE.BIN', ok=True); v.put(n, open(L + '/cpu3d/glide2x_plain.dll', 'rb').read(), G[1][1:].replace('\\', '/') + '/GLIDE2X.DLL'); print(n, 'ready')
if a[0] == 'run':
    v.V = qbd.V = V; sec, first, gap, cnt = map(float, a[2:6])
    v.put(n, f'@echo off\r\nset FX_GLIDE_NO_SPLASH=1\r\nset FX_GLIDE_SWAPINTERVAL=0\r\n{G[0]}d:\r\ncd {G[1]}\r\nif exist running.ini del running.ini\r\n\\grun {int(sec)} {G[2]}\r\ncd \\\r\nrundll32.exe shell32.dll,SHExitWindowsEx 5\r\n'.encode(), 'GTRUN.BAT')
    b = qbd.start(n, cpu='pentium2,-apic,-fxsr,-sep'); t0 = time.time(); print('desktop after', b.desktop(400), 's', flush=True); b.key('Escape'); b.key('MetaLeft', 'KeyR', delay=3); b.type('d:\\gtrun.bat\n'); t = time.time(); q = qc.Qmp(f'{V}/{n}.qmp2')
    for k in range(int(cnt)):
        while time.time() - t < first + k * gap: time.sleep(0.5)
        try: qc.grab(q, f'{C}/{n}_{k}', 0x10000000, 0x7fffffff); print(round(time.time() - t), 's', flush=True)
        except (SystemExit, Exception) as e: print(k, round(time.time() - t), 's', repr(e)[:200], flush=True); q.q('cont')
    b.q('quit'); print('end')
