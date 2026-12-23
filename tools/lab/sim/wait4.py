"""wait4.py <file> <regex> <max s>: wait until a line matches, print the last lines"""
import re, sys, time
f, r, T = sys.argv[1], sys.argv[2], float(sys.argv[3]); t0 = time.time()
while time.time() - t0 < T:
    try: t = open(f, errors='replace').read()
    except OSError: t = ''
    if re.search(r, t): break
    time.sleep(1)
print(f'{time.time() - t0:.0f} s'); print('\n'.join(t.rstrip().split('\n')[-16:]))
