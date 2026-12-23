"""audlvl.py <seconds> [label]: level of the samples that go to HDMI (peak of one picture's time, about every 60 ms): time course in dBFS"""
import json, sys, time, urllib.request
T = float(sys.argv[1]); L = []; t0 = time.time()
while time.time() - t0 < T:
    try: o = json.loads(urllib.request.urlopen('http://127.0.0.1:8652/audio', timeout=5).read()); L.append((time.time() - t0, o['aud_peak'], o['aud_nz']))
    except Exception as e: time.sleep(0.2)
    time.sleep(0.03)
import math
db = lambda x: 20 * math.log10(max(x, 1) / 32768); P = [x[1] for x in L]
print(f"{sys.argv[2] if len(sys.argv) > 2 else ''} {len(L)} samples: lowest peak {min(P)} ({db(min(P)):.1f} dBFS), median {sorted(P)[len(P) // 2]}, highest {max(P)} ({db(max(P)):.1f} dBFS)")
n = max(1, len(L) // 40); print(' '.join(str(max(P[i:i + n])) for i in range(0, len(P), n)))
