"""endsoak.py: ends my running soak.py and the replay script it has started"""
import os, re, signal, subprocess
for l in subprocess.run(['ps', '-Ao', 'pid,command'], capture_output=True, text=True).stdout.split('\n'):
    m = re.match(r'\s*(\d+)\s+(.*)', l)
    if m and '/bin/zsh' not in m[2] and re.search(r'-B (soak|screplay)\.py s26', m[2]): os.kill(int(m[1]), signal.SIGTERM); print('ended', m[2][-60:])
