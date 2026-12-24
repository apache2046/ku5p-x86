"""boardq.py <fullboard arguments>...: queue for the board: waits until neither after.py nor fullboard.py runs and it has the lock, then starts fullboard.py (the board can do one thing at a time)"""
import labpath
import fcntl, os, subprocess, sys, time
labpath.cd('board')
def busy():
    r = subprocess.run(['ps', '-Ao', 'pid,command'], capture_output=True, text=True).stdout.split('\n')
    return [l for l in r if 'ython' in l.split('-c source')[0] and ('fullboard.py /' in l or 'board/after.py /' in l) and '/bin/zsh' not in l]
L = open('board.lock', 'w'); fcntl.flock(L, fcntl.LOCK_EX); n = 0
while n < 3:                                             # three times in a row nothing: between two runs there is a short gap
    n = 0 if busy() else n + 1; time.sleep(4)
sys.exit(subprocess.run(['../venv/bin/python', '-B', 'fullboard.py', *sys.argv[1:]]).returncode)
