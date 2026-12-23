"""pcw.py: raw telemetry words, a few samples (which word is the PC)"""
import sys; sys.path.insert(0, '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools'); import ku5_jtag_probe as k
j = k.FtdiJtag()
try:
    for _ in range(6): print(' '.join(f'{x:08x}' for x in j.user4_xfer(0)))
finally: j.close()
