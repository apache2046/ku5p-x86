"""refs5.py: when the Doom recording is done: finer reference recordings of Hexen, Heretic and Strife one after another"""
import labpath
import os, subprocess, time
S = labpath.LAB
while not os.path.exists(S + '/vid/ref/doom2.npy'): time.sleep(15)
time.sleep(5)
for n, mx, c in (('hexen2', '2400', ['cd \\era\\hexen', 'hexen -timedemo demo1 -nosound < key.txt > t1.txt']), ('heretic2', '2400', ['cd \\era\\heretic', 'heretic -timedemo demo1 -nosound > t1.txt']), ('strife2', '3600', ['cd \\era\\strife', 'strife -timedemo demo1 -nosound > t1.txt'])):
    print(subprocess.run([S + '/venv/bin/python', '-B', S + '/vid/refs4.py', n, '0.4', mx] + c, capture_output=True, text=True).stdout.strip(), flush=True)
