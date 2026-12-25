"""trials.py <tag> <vm>[:<runs side by side>][,<vm>...] <directive>[,<directive>...] [over=0.08] [threads=4] [route] [stop=<ns>]: several placements of one netlist (.build/<tag>/fpga/out_pc_soc/post_opt.dcp, which may
still be on its way), then the list of their timing after physical optimisation, best first; with 'route' the best one is routed (route_trial.tcl) in the first VM. A placement costs about half an hour,
the luck of the placement is worth more than most changes of the RTL (docs/research/optimize.md, section 3)."""
import os, queue, re, subprocess, sys, threading, time
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))); tag, vms, dirs = sys.argv[1:4]; B = f'{W}/.build/{tag}'; O = {k: v for k, v in (a.split('=') for a in sys.argv[4:] if '=' in a)}
over, th = O.get('over', '0.08'), O.get('threads', '4'); Q = queue.Queue(); R = {}; t0 = time.time(); say = lambda *a: print(time.strftime('%H:%M:%S'), *a, flush=True)
for d in dirs.split(','): Q.put(d)
def run(vm, tcl, log, **e):
    subprocess.run(['sh', W + '/fpga/snap_build.sh', tag], cwd=W, env=dict(os.environ, VM=vm, NOSNAP='1', TCL=tcl, LOG=log, THREADS=th, **e), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); return open(f'{B}/vivado_{log}.log', errors='replace').read()
def worker(vm):
    while True:
        try: d = Q.get_nowait()
        except queue.Empty: return
        say(f'{d} in {vm}'); t = run(vm, 'place_trial.tcl', 'trial_' + d, PLACE_DIR=d, OVER=over); m = re.search(r'>>> TRIAL (\S+) over=\S+ WNS=(\S+) TNS=(\S+) endpoints=(\d+) congestion=(\d+)', t)
        if m: R[d] = (float(m[2]), float(m[3]), int(m[4]), int(m[5])); say(f'{d}: WNS {m[2]}, TNS {m[3]}, {m[4]} endpoints, congestion {m[5]}')
        else: say(d, 'failed:', (re.findall(r'^ERROR.*', t, re.M) or [t[-200:]])[-1][:200])
if __name__ == '__main__':
    P = f'{B}/fpga/out_pc_soc/post_opt.dcp'
    while not os.path.exists(P): time.sleep(20)
    s = -1
    while os.path.getsize(P) != s: s = os.path.getsize(P); time.sleep(15)
    for f in ('place_trial.tcl', 'route_trial.tcl', 'finish.tcl', 'closing_lib.tcl', 'closing.tcl', 'lastmile.tcl', 'soc_clock.tcl'): subprocess.run(['cp', f'{W}/fpga/{f}', f'{B}/fpga/'], check=True)
    T = [threading.Thread(target=worker, args=(v.split(':')[0],)) for v in vms.split(',') for _ in range(int((v.split(':') + ['1'])[1]))]; [t.start() for t in T]; [t.join() for t in T]
    L = sorted(R.items(), key=lambda x: x[1][0] + x[1][1] / 2000, reverse=True); say(f'{len(R)} placements in {(time.time() - t0) / 60:.0f} min:')
    for d, r in L: print(f'  {d:26s} WNS {r[0]:+.3f}  TNS {r[1]:+9.2f}  {r[2]:5d} endpoints  congestion {r[3]}')
    if 'route' in sys.argv and L: d = L[0][0]; say('routing', d); t = run(vms.split(',')[0].split(':')[0], 'route_trial.tcl', 'route_' + d, IN_DCP=f'out_pc_soc/pl_{d}.dcp'); print('\n'.join(l[:160] for l in t.split('\n') if l.startswith('>>>') or l.startswith('ERROR')))
