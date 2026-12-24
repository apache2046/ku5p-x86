"""test_view.py: checks of KU5View.app without the board and without a window: (1) a random picture in the middle of a black 1280x720 frame, for every window size of the board: cropped to exactly that window, every dot equal;
(2) with 'live': the picture that is on the board now, the window's path against the board's frame buffer (network, port 8652), which has nothing to do with the capture card: this finds exchanged colours;
(3) the key and mouse events against a small HTTP server: nothing before it is switched on, right order, nothing left pressed after the release"""
import http.server, json, os, subprocess, sys, tempfile, threading, numpy as np
from PIL import Image
B = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../.build/KU5View.app/Contents/MacOS/ku5view'); r = np.random.default_rng(2); bad = 0
with tempfile.TemporaryDirectory() as D:
    for w, h in ((512, 384), (640, 400), (640, 480), (720, 400), (800, 600), (960, 600), (960, 720), (1024, 720), (1280, 700), (1280, 720)):
        p = r.integers(1, 256, (h, w, 3), dtype=np.uint8); a = np.zeros((720, 1280, 3), np.uint8); y, x = (720 - h) // 2, (1280 - w) // 2; a[y:y + h, x:x + w] = p; a[..., ::-1].tofile(D + '/a.raw'); o = subprocess.run([B, '--test', D + '/o.png', D + '/a.raw'], capture_output=True, text=True); q = np.asarray(Image.open(D + '/o.png').convert('RGB'))
        ok = o.returncode == 0 and q.shape == p.shape and int(np.abs(q.astype(int) - p).max()) <= 1; bad += not ok; print(f'{w}x{h}:', o.stdout.strip().replace('\n', '; '), 'drawn', q.shape[1::-1], 'largest difference', int(np.abs(q.astype(int) - p).max()) if q.shape == p.shape else '-', '' if ok else '  <<< WRONG')
if 'live' in sys.argv:
    import io, time, urllib.request
    for k in range(6):
        fb = lambda: np.asarray(Image.open(io.BytesIO(urllib.request.urlopen('http://127.0.0.1:8652/screenshot.png', timeout=15).read())).convert('RGB')).astype(int)
        with tempfile.TemporaryDirectory() as D: a = fb(); subprocess.run([B, '--test', D + '/o.png'], capture_output=True); v = np.asarray(Image.open(D + '/o.png').convert('RGB')).astype(int); b = fb()
        if np.array_equal(a, b) and v.shape == a.shape: break
        time.sleep(0.5)
    e = [100 * (np.abs(x - v).max(2) < 9).mean() for x in (a, a[..., ::-1])] if v.shape == a.shape else [0, 0]; ok = e[0] > 99.9 and e[1] < 99; bad += not ok; print(f'live against the frame buffer {a.shape[1]}x{a.shape[0]}: {e[0]:.2f} % of the dots equal; with red and blue exchanged {e[1]:.2f} %', '' if ok else '  <<< WRONG (or something moves, or a grey picture)')
L = []
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(s): L.append((s.path, json.loads(s.rfile.read(int(s.headers['Content-Length']))))); s.send_response(204); s.end_headers()
    def log_message(s, *a): pass
S = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H); threading.Thread(target=S.serve_forever, daemon=True).start(); print(subprocess.run([B, '--testinput', str(S.server_port)], capture_output=True, text=True).stdout.strip())
K = [(e['c'], e['d']) for _, e in L if e['t'] == 'k']; M = [e for _, e in L if e['t'] == 'm']; want = [('KeyH', 1), ('KeyH', 0), ('ShiftLeft', 1), ('KeyI', 1), ('KeyI', 0), ('ShiftLeft', 0), ('Escape', 1), ('ControlLeft', 1)]; down = set()
for c, d in K: down.add(c) if d else down.discard(c)
t = {'keys in order': K[:8] == want, 'nothing left pressed': not down, 'no "a" from before and after': ('KeyA', 1) not in K, 'movement adds up': (sum(e['dx'] for e in M), sum(e['dy'] for e in M)) == (297, 33), 'at most 127 in a packet': max(abs(e['dx']) for e in M) <= 127, 'click': [e['b'] for e in M if not e['dx'] and not e['dy']] == [1, 0]}
for k, v in t.items(): print('ok   ' if v else 'WRONG', k); bad += not v
if bad: print(K, M)
sys.exit(bad != 0)
