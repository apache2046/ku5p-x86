"""pimon.py <n> <seconds>: run RUNPI <n> on the board; every few seconds MIPS / IPC (JTAG) and the disk requests of my server"""
import re, subprocess, sys, time
import run, sc
b = sc.b; P = '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py'; print(b.stat())
run.start('command', b); time.sleep(2.5); b.type('d:\n', 0.03); b.type('cd \\erag\\superpi\n', 0.03); b.type('del result.txt\n', 0.03); time.sleep(0.5); b.type(f'runpi {sys.argv[1]}\n', 0.03); t0 = time.time(); s0 = b.stat()
while time.time() - t0 < float(sys.argv[2]):
    o = subprocess.run(['python3', '-B', P, '--fps', '4'], capture_output=True, text=True).stdout; s = b.stat(); m = re.search(r'avg_mips=([\d.]+)', o); i = re.search(r'IPC=([\d.]+)\s+L1D_miss=([\d.]+)%\s+L2_DDR4=([\d.]+)%', o); f = re.search(r'([\d.]+)/1kI', o)
    d = {k: s[k] - s0[k] for k in s if isinstance(s[k], (int, float)) and isinstance(s0.get(k), (int, float)) and s[k] != s0[k]}; s0 = s
    print(f'{time.time() - t0:5.0f} s  MIPS {m and m[1]}  IPC {i and i[1]} L1D {i and i[2]}% DDR {i and i[3]}%  flush {f and f[1]}/kI  disk {str(d)[:170]}', flush=True)
b.snap('pi_w.png'); b.type('exit\n', 0.03)
