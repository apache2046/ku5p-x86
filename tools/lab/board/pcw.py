"""pcw.py: raw telemetry words, a few samples (which word is the PC)"""
import labpath
import sys; sys.path.insert(0, (labpath.W + '/tools')); import ku5_jtag_probe as k
j = k.FtdiJtag()
try:
    for _ in range(6): print(' '.join(f'{x:08x}' for x in j.user4_xfer(0)))
finally: j.close()
