"""watch.py <seconds> [log]: looks at every picture of the running "uvcrgb serve" (read only) and notes when the card shows its own colour (16,16,16: it has no picture from the HDMI input; black of the FPGA is 0,0,0),
with what the service knows at that time: TMDS clock measured by the card, bad and lost pictures, USB errors. A gap without any new picture is noted, too"""
import mmap, struct, sys, time
import _posixshmem, os
import numpy as np
SLOTS, MAXF, DATA = 32, 1920 * 1080 * 3, 16384
f = _posixshmem.shm_open('/ku5hdmi', os.O_RDONLY, mode=0); m = mmap.mmap(f, DATA + SLOTS * MAXF, prot=mmap.PROT_READ); os.close(f)
def head(): seq, stop, w, h, size, on, bad, lost, usb, clk, act, fps, _, beat = struct.unpack_from('<QQIIIIQQQIIIId', m, 0); return dict(seq=seq, w=w, h=h, size=size, on=on, bad=bad, lost=lost, usb=usb, clk=clk, act=act, fps=fps)
def slot(n): return struct.unpack_from('<Q', m, 80 + 16 * (n % SLOTS))[0]
log = open(sys.argv[2], 'a') if len(sys.argv) > 2 else None
def say(*a):
    s = time.strftime('%d.%m. %H:%M:%S ') + ' '.join(map(str, a)); print(s, flush=True)
    if log: log.write(s + '\n'); log.flush()
state = lambda h: ' '.join(f'{k} {h[k]}' for k in ('clk', 'act', 'fps', 'on', 'bad', 'lost', 'usb'))
h = head(); n = h['seq']; end = time.time() + float(sys.argv[1]); say('begin', f"{h['w']}x{h['h']}", state(h)); seen = missed = grey = events = 0; since = None; last = time.time(); quiet = False; worst = {}
while time.time() < end:
    h = head(); q = h['seq']
    if q == n:
        if time.time() - last > 0.5 and not quiet: quiet = True; events += 1; say('no new picture for 0.5 s;', state(h))
        time.sleep(0.004); continue
    if quiet: say(f'pictures again after {time.time() - last:.2f} s;', state(h)); quiet = False
    last = time.time()
    if q - n > SLOTS - 4: missed += q - n - 1; n = q - 1
    while n < q:
        n += 1; a = np.frombuffer(m, np.uint8, h['size'], DATA + (n % SLOTS) * MAXF)[::4999].copy()           # (4999: a prime number, so all three colours and many places)
        if slot(n) != n: missed += 1; continue
        g = bool((a == 16).all()) and bool((np.frombuffer(m, np.uint8, h['size'], DATA + (n % SLOTS) * MAXF) == 16).all())                                      # (few places first, then every dot)
        if slot(n) != n: missed += 1; continue
        seen += 1
        if g and since is None: since = (n, time.time()); events += 1; say('GREY from picture', n, state(h))
        if g: grey += 1
        if not g and since is not None: say(f'picture again after {n - since[0]} pictures, {time.time() - since[1]:.2f} s;', state(h)); since = None
say(f'end: {seen} pictures seen, {missed} not seen, {grey} grey, {events} events;', state(head()))
