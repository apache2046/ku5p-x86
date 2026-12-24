"""state.py [seconds [interval]]: what the disk server knows about the board (GET /state), once or for a while: version of the link, sectors sent ahead, writes that wait, input"""
import json, sys, time, urllib.request
T = float(sys.argv[1]) if len(sys.argv) > 1 else 0; I = float(sys.argv[2]) if len(sys.argv) > 2 else 2; t0 = time.time(); last = None
while True:
    d = json.loads(urllib.request.urlopen('http://127.0.0.1:8652/state', timeout=5).read()); c = {k: v for k, v in d.items() if last is None or last.get(k) != v}; last = d
    print(f'{time.time() - t0:6.1f} s ', json.dumps(c, ensure_ascii=False)[:900], flush=True)
    if time.time() - t0 >= T: break
    time.sleep(I)
