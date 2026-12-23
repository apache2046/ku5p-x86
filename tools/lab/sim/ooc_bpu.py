"""module synthesis of the branch predictor, 4096 and 16384 entries"""
from ku import *
print(sh(PY, '-B', S + '/t/ooc2.py', 'bpu2', 'vivado', 'bpu', S + '/v/tg16', timeout=1800))
