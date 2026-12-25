"""iq3.py: builds the two queue experiments (one after the other: the computer is busy), then compares them with the same source without the change (clk7a) in scenes of every kind"""
import subprocess, sys
from ku import *
for n in ('iqn_8_16', 'iqn_16_8'): print(subprocess.run([PY, '-B', S + '/t/ckb.py', f'{S}/v/{n}', n], capture_output=True, text=True).stdout.strip()[-200:], flush=True)
sc = 'gm/caesar3_0,gm/caesar3_1,gm/caesar3_2,gm/mtm_1,gm/heroes3_2,gm/tribes_0,data/sc200_0,data/sc200_3,data/long_late_1,data/long_mid_0,data/rab_1,data/bota1_1,gam/q2_1,gam/wq_0,app/mpeg2_0,app/xviddec_0,app/winamp_0,app/lame_0,era/mgrid,era/go,era/gcc'
r = subprocess.run([PY, '-B', S + '/t/spd.py', '600000', '4', sc, 'clk7a', 'iqn_8_16', 'iqn_16_8'], capture_output=True, text=True); print(r.stdout + r.stderr[-400:])
