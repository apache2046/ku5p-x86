"""adoptroute.py <tag> <directive>: the result of routeone.py (out_<directive>) becomes the result of the build (out_pc_soc), where mkrelease.py and the checks look for it. Files that are there already (of another routing) stop it"""
import os, sys, labpath
t, d = sys.argv[1:3]; F = f'{labpath.W}/.build/{t}/fpga/'; A = F + f'out_{d}/'; B = F + 'out_pc_soc/'
L = [f for f in sorted(os.listdir(A)) if not f.startswith('pl_') and os.path.isfile(A + f)]; there = [f for f in L if os.path.exists(B + f) and not os.path.samefile(A + f, B + f)]
if there: sys.exit(f'already in out_pc_soc: {there}')
for f in L:
    if not os.path.exists(B + f): os.link(A + f, B + f)
print(len(L), 'files:', ' '.join(L))
