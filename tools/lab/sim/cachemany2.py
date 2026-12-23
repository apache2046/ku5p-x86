"""cachemany.py <tree> <clocks> <jobs> <first seed> <n>: module bench of the caches (built by regress.py --only caches) with many seeds: failures and a summary"""
import concurrent.futures as cf, subprocess, sys
R, clk, j, s0, n = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
def run(s): return s, subprocess.run([R + '/sim/obj_c2/caches', clk, str(s)], capture_output=True, text=True).stdout.strip()
ok = 0; pi = 0
with cf.ThreadPoolExecutor(j) as ex:
    for s, o in ex.map(run, range(s0, s0 + n)):
        if o.split('\n')[-1].startswith('PASS'): ok += 1
        else: print('\n'.join(x[:260] for x in o.split('\n')[:3]))
        pi += '(pipelined' in o
print(f'{ok}/{n} passed, {pi} of them with the pipelined memory')
