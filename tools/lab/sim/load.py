"""load.py: who uses the processors?"""
from ku import *
import collections
c = collections.Counter(); n = collections.Counter()
for l in sh('ps', '-Ao', 'pcpu=,command=').split('\n'):
    p = l.split(None, 1)
    if len(p) == 2: k = ' '.join(p[1].split()[:3])[-70:]; c[k] += float(p[0]); n[k] += 1
for k, v in c.most_common(16): print('%6.1f %3d %s' % (v, n[k], k))
