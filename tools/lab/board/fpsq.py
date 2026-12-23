"""fpsq.py <seconds> [label]: frame rate and the main counters on one line"""
import re, subprocess, sys
o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--fps', sys.argv[1]], capture_output=True, text=True).stdout
g = lambda k: (re.search(k + r'=([\d.]+)', o) or ['', '?'])[1]
print((sys.argv[2] if len(sys.argv) > 2 else '') + f': {g("avg_uniq_fps")} fps (refresh {g("avg_vs")} Hz), IPC {g("IPC")}, L1D misses {g("L1D_miss")} %, L2 {g("L2_DDR4")} %, {g("avg_mips")} MIPS')
