"""fpsq.py <seconds> [label]: frame rate and the main counters on one line"""
import labpath
import subprocess, sys
import pmu
o = subprocess.run(['python3', '-B', (labpath.W + '/tools/ku5_jtag_probe.py'), '--fps', sys.argv[1]], capture_output=True, text=True).stdout
r = pmu.read(o); g = lambda k: '?' if r[k] is None else r[k]
print((sys.argv[2] if len(sys.argv) > 2 else '') + f': {g("fps")} fps (refresh {g("vs")} Hz), IPC {g("ipc")}, L1D misses {g("l1d")} %, L2 {g("l2")} %, {g("mips")} MIPS' + ('' if r['valid'] else ', NOT VALID: ' + r['reason']))
