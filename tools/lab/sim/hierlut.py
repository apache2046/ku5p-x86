"""hierlut.py <hierarchical utilization report> [min LUTs]: LUTs, of these logic / LUTRAM / SRL, FFs, block RAM for every module"""
import sys
m = int(sys.argv[2]) if len(sys.argv) > 2 else 700
for l in open(sys.argv[1]):
    c = [x.rstrip() for x in l.strip().strip('|').split('|')]
    if len(c) < 8: continue
    if 'Total LUTs' in l: print(' '.join(x.strip()[:14].rjust(14) if i > 1 else x.strip()[:44].ljust(44) for i, x in enumerate(c[:11]))); continue
    try: n = int(c[2])
    except ValueError: continue
    if n >= m: print(c[0][:44].ljust(44), c[1].strip()[:22].ljust(22), ' '.join(x.strip().rjust(8) for x in c[2:11]))
