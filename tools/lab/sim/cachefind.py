"""cachefind.py <tree> <clocks> <jobs> <first seed> <n>: seeds that fail"""
import concurrent.futures as cf, subprocess, sys
R, clk, j, s0, n = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
def run(s): return s, subprocess.run([R + '/sim/obj_c2/caches', clk, str(s)], capture_output=True, text=True).stdout.strip()
with cf.ThreadPoolExecutor(j) as ex:
    for s, o in ex.map(run, range(s0, s0 + n)):
        if not o.split('\n')[-1].startswith('PASS'): print(s); print('\n'.join(x[:330] for x in o.split('\n')[:4]))
