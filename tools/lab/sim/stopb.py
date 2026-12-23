"""stopb.py <tag>: stop my board build <tag> (its container is recognised by the working directory .build/<tag>/fpga)"""
import json, sys
from ku import *
for ctx in ('colima-vivado2025', 'colima-vivado'):
    for i in sh('docker', '--context', ctx, 'ps', '-q').split():
        d = json.loads(sh('docker', '--context', ctx, 'inspect', i))[0]['Config']['WorkingDir']; print(ctx, i, d)
        if d == f'/work/ku5p-x86-claude/.build/{sys.argv[1]}/fpga': print('stopped', sh('docker', '--context', ctx, 'stop', '-t', '5', i))
