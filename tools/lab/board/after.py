"""after.py <fullboard arguments>...: waits until no other fullboard.py runs, then starts it (the board can do one thing at a time)"""
import labpath
import os, subprocess, sys, time
labpath.cd('board')
def busy(): return [l for l in subprocess.run(['pgrep', '-fl', 'fullboard.py'], capture_output=True, text=True).stdout.split('\n') if 'after.py' not in l and 'python' in l.lower() and 'fullboard.py /' in l]
while busy(): time.sleep(5)
sys.exit(subprocess.run(['../venv/bin/python', '-B', 'fullboard.py', *sys.argv[1:]]).returncode)
