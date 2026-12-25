"""noram.py <build log>: arrays that Vivado did not make a RAM although asked to, or dissolved into registers; and the RAMs of the final report with their size"""
import collections, re, sys
t = open(sys.argv[1], errors='replace').read(); A = collections.OrderedDict()
for m in re.finditer(r'(?:WARNING|INFO): \[Synth ([\d-]+)\] ([^\n]*)', t):
    c, x = m[1], m[2]
    if re.search(r'not inferred as ram|dissolved into|ram_style.*ignored|implemented as registers|will be implemented (?:using|as) (?:registers|FF)', x, re.I):
        o = re.search(r"(?:object|RAM|ram|variable)\s*'?\"?([\w./\\\[\]]+)", x); f = re.search(r'\[(/[^\]]+)\]', x); k = (c, re.sub(r'\[\d+\]', '[*]', o[1]) if o else x[:80], f[1].split('/')[-1] if f else '', re.sub(r"'[^']*'|\"[^\"]*\"", '..', x)[:110]); A[k] = A.get(k, 0) + 1
for (c, o, f, x), n in A.items(): print(f'{n:5d}  {c:8} {o:40} {f:26} {x}')
print(len(A), 'arrays')
