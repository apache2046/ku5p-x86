"""bootloop.py <tag> <n> [timeout s]: reset the PC (JTAG) n times without configuring the FPGA; time until the desktop is there; a picture, the registers and the server's log when it is not"""
import os; os.chdir('/tmp/ku5/board/')
import subprocess, sys, time
from bd import B
P = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py'; tag, n = sys.argv[1], int(sys.argv[2]); to = sys.argv[3] if len(sys.argv) > 3 else '45'; bad = 0
for i in range(n):
    subprocess.run(['python3', '-B', P, '--soft-reset'], capture_output=True); t0 = time.time(); r = subprocess.run(['../venv/bin/python', '-B', 'deskwait.py', to], capture_output=True, text=True); ok = r.returncode == 0
    print(i, 'desktop' if ok else 'NO DESKTOP', f'{time.time() - t0:.0f} s', r.stdout.strip()[-120:].replace('\n', ' | '), flush=True)
    if not ok:
        bad += 1; s = B().snap(f'boot_{tag}_{i}.png'); x = subprocess.run(['python3', '-B', P, '--xray'], capture_output=True, text=True).stdout; open(f'boot_{tag}_{i}.txt', 'w').write(x); print('   picture', s, open('server_run.log').read().strip().split('\n')[-1][:120]); print('\n'.join('   ' + l[:200] for l in x.split('\n')[:14]))
print(f'{n - bad}/{n} boots reached the desktop')
