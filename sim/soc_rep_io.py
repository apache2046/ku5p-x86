#!/usr/bin/env python3
"""tests/dos/repio.asm in the SoC simulator, in place of the BIOS (no POST, a few seconds): clocks for each element of REP INS / REP OUTS at the data port of
the disk controller, in real mode and as the disk driver of Windows 98 does it (ring 0, paging), and the data, also with interrupts and a page fault.
   soc_rep_io.py [--check] [--ram-lat N] [simulator ...]"""
import os, re, shutil, struct, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIM = {'IN AX, MOV, one at a time': 20, 'REP INSW': 2.6, 'REP INSD': 2.8, 'REP INSD to a word address': 20, 'REP OUTSW': 3.2, 'REP OUTSD': 4.0,
       'ring 0, paging: REP INSD': 2.8, 'ring 0, paging: REP INSW': 2.6, 'ring 0, paging: REP OUTSD FS:': 4.0, 'ring 0, paging: REP OUTSW': 3.2}      # one at a time: 16, 18, 18, 18, 12, 12


def run(tb, lat):
    with tempfile.TemporaryDirectory() as d:
        os.makedirs(d + '/soc/firmware'); subprocess.run(['nasm', '-f', 'bin', '-DROM', ROOT + '/tests/dos/repio.asm', '-o', d + '/rom'], check=True); b = open(d + '/rom', 'rb').read(); assert len(b) == 65536
        open(d + '/soc/firmware/boot0_pci_256.hex', 'w').write('\n'.join(b[i:i + 32][::-1].hex() for i in range(0, 65536, 32)) + '\n')       # (the simulator reads it from the current folder)
        for f in ('64V1506_256.hex', '64V1506.hex'): shutil.copy(f'{ROOT}/soc/firmware/{f}', d + '/soc/firmware/')
        open(d + '/disk', 'wb').write(b''.join(struct.pack('<I', i * 0x9E3779B1 & 0xFFFFFFFF) for i in range(128 * 64)))
        o = subprocess.run([os.path.abspath(tb), '--disk', d + '/disk', '--no-post', '--stop-on', '#', '--ram-lat', str(lat), '--max-cycles', '20000000'], cwd=d, capture_output=True, text=True).stdout
    return {re.sub(r'\s+', ' ', a).strip(): float(b) for a, b in re.findall(r'^\[CON\] (\S.*?) +(\d+\.\d\d)$', o, re.M)}, 'data right' in o, o


if __name__ == '__main__':
    A = sys.argv[1:]; lat = int(A.pop(A.index('--ram-lat') + 1)) if '--ram-lat' in A else 25; T = [a for a in A if not a.startswith('--')] or [ROOT + '/soc/sim/tb_pc_soc']; R = [run(t, lat) for t in T]
    for k in LIM: print(f'  {k:30}', '  '.join(f'{r[0].get(k, 0):7.2f}' for r in R))
    print('  data', ' ' * 25, '  '.join('  right' if r[1] else '  WRONG' for r in R))
    if '--check' in A:
        q, ok, o = R[0]; bad = [f'{k}: {q.get(k)}' for k, v in LIM.items() if not 0 < q.get(k, 0) <= v] + ([] if ok else ['the data', o[-600:]]); print('FAIL: ' + '; '.join(bad) if bad else 'as fast as it should be'); sys.exit(bool(bad))
