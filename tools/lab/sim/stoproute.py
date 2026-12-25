"""stoproute.py <vm> <text in the command>: ends the Vivado container whose command contains the text"""
import subprocess, sys
vm, x = sys.argv[1:3]; d = lambda *a: subprocess.run(['docker', '--context', 'colima-' + vm, *a], capture_output=True, text=True).stdout
for i in d('ps', '-q').split():
    c = d('inspect', '--format', '{{.Config.Cmd}}', i)
    if x in c: print('ended', d('kill', i).strip(), c.strip()[:120])
    else: print('goes on', i, c.strip()[-60:])
