"""gtrace_run2.py ut|un SECONDS [picture interval]: the game with the logging Glide in QEMU: \\grun ends it after SECONDS, then Windows shuts down (so that everything is on the disk); the log -> trace/raw/<name>.bin, the game's own log -> trace/raw/<name>.log"""
import os, sys, time
import gtrace_vm as v
import qbd
n, sec, every = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) > 3 else 20; R = v.O + '/raw'; os.makedirs(R, exist_ok=True)
G = {'ut': ('regedit /s d:\\reg\\UT.reg\r\n', '\\UT\\SYSTEM', 'unrealtournament.exe ini=utgl.ini exec=kubench.txt'), 'un': ('', '\\UNREAL\\SYSTEM', 'unreal.exe unreal.unr ini=unrealgl.ini')}[n]
v.m('mdel', '-i', f'{v.V}/{n}.img@@{v.D}', '::/GTRACE.BIN', ok=True)
v.put(n, f'@echo off\r\nset FX_GLIDE_NO_SPLASH=1\r\nset FX_GLIDE_SWAPINTERVAL=0\r\nset GTRACE=D:\\GTRACE.BIN\r\n{G[0]}d:\r\ncd {G[1]}\r\nif exist running.ini del running.ini\r\n\\grun {sec} {G[2]}\r\ncd \\\r\nrundll32.exe shell32.dll,SHExitWindowsEx 5\r\n'.encode(), 'GTRUN.BAT')
b = qbd.start(n); t0 = time.time(); print('desktop after', b.desktop(240), 's', flush=True); b.key('Escape'); b.key('MetaLeft', 'KeyR', delay=3); b.type('d:\\gtrun.bat\n'); t = time.time(); k = 0
while time.time() - t < sec + 200 and os.path.exists(f'{v.V}/{n}.pid'):
    time.sleep(every)
    try: b.snap(f'{v.V}/{n}_{k:02d}.png')
    except (OSError, ValueError): break
    k = (k + 1) % 60
print('guest', 'still there' if os.path.exists(f'{v.V}/{n}.pid') else 'shut down', round(time.time() - t), 's', k, 'pictures')
if os.path.exists(f'{v.V}/{n}.pid'):
    try: b.q('quit')
    except (OSError, ValueError): pass
time.sleep(2); S = G[1][1:].replace('\\', '/')
for a, o in (('GTRACE.BIN', f'{n}.bin'), (S + ('/UNREAL~1.LOG' if n == 'ut' else '/UNREAL.LOG'), f'{n}.log')):
    try: v.m('mcopy', '-o', '-n', '-i', f'{v.V}/{n}.img@@{v.D}', '::/' + a, f'{R}/{o}'); print(o, os.path.getsize(f'{R}/{o}'))
    except AssertionError as e: print(a, e)
