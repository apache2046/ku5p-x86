"""xr.py <n> <s>: the state of the CPU n times"""
import subprocess, sys, time
for i in range(int(sys.argv[1])):
    o = subprocess.run(['python3', '-B', '/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py', '--xray'], capture_output=True, text=True).stdout
    print('\n'.join(l for l in o.split('\n') if any(k in l for k in ('CPU Core', 'SysRegs', 'GPRs', 'IRQ', 'Fault', '!#UD'))), '\n', flush=True); time.sleep(float(sys.argv[2]))
