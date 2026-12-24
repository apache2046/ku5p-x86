#!/usr/bin/env python3
"""
ku5_look.py: the part of ku5_server.py that reads the FPGA's memory for GET /look, as a program of its own: whatever Python computes in the server, the disk of the PC waits for. The server starts it when it is
wanted for the first time, and it ends with the server.

The FPGA answers a question (packet 42h) with 512 bytes (43h), always to the port of the server. The loop there does only what nobody else can do: it puts the 512 bytes into memory that both programs have, and
after every round it says which ones came. Here are the questions, the repetition of those that got lost, and the web client: its answer is written to it from here.

Memory    byte 0, 1: number of the part that is being read. The server takes only answers with this number (they carry the one of their question), so a late one cannot get into the next part.
          from byte 4096 on: N times 512 bytes; the bytes from line l of the DDR4 on are at place (l / 16) % N.
Sockets   standard input: what is wanted (JSON, with the connection of the web client), "done", "none" (no answer from the FPGA) or "cut" (the client has only a part) back; its end is the end of this program.
          The second one: what came, 6 bytes each: number of the part, line.
"""
import json, mmap, os, select, signal, socket, struct, sys, time

N = 512                                                                                    # pieces of 512 bytes in the memory; a part ends where the places begin again, and goes to the client
MOST = int(os.environ.get('KU5_LOOKS', 16))                                                # questions on their way: never more than the queue of the FPGA has places for all packets. What does not fit in is lost, also a
                                                                                           # sector the PC waits for (another number: for tests)
BURST, PAUSE = 8, 6e-5                                                                     # at most 8 at once, then 60 us nothing: the FPGA needs 5 us for each


class Reader:
    def __init__(s, ctl, m, new): s.ctl, s.m, s.new = ctl, m, new; s.no = int.from_bytes(os.urandom(2), 'little') & 0x7FFF; s.win = float(MOST); s.rto = 0.005

    def part(s, a, n, to):
        """pieces a to a + n - 1 into the memory. False: no answer. A question is repeated after 5 ms, or later if answers take longer (after a fixed time an FPGA that is slow for once gets the same questions again and again,
        and answers little else). It gives up after 16 times without any answer in between, 7 s when answers are usually quick"""
        s.no = s.no % 0x7FFF + 1; no = s.no.to_bytes(2, 'little'); s.m[:2] = no; head = b'KU5P\x42\0' + no                     # (numbers from 8000h on are the server's own)
        here = bytearray(n); twice = bytearray(n); left = n; nxt = vain = 0; air = {}; again = []; t_next = 0.0; rest = time.monotonic()
        while left:
            now = time.monotonic()
            if now - rest > 0.01: time.sleep(0.0001); rest = now = time.monotonic()        # (see prompt in ku5_server.py)
            room = int(s.win) - len(air)
            if (room >= 4 or not air) and now >= t_next:                                   # (several at a time: the server's loop has one round for all of them then)
                t_next = now + PAUSE; k = min(room, BURST)
                while k and (again or nxt < n):
                    if again:
                        i = again.pop()
                        if here[i]: continue
                    else: i = nxt; nxt += 1
                    try: s.k.sendto(head + (a + i << 4).to_bytes(8, 'little'), to)
                    except OSError: pass                                                   # (no room in the queue of the network port, no cable: as if it had been lost)
                    air[i] = now; k -= 1; room -= 1
            wait = PAUSE if room >= 4 and (again or nxt < n) or not air else max(0.0002, next(iter(air.values())) + s.rto - now)
            r = select.select([s.new, s.ctl], [], [], wait)[0]
            if s.ctl in r: sys.exit()                                                      # (the server has ended)
            now = time.monotonic()
            if not r and air and now - next(iter(air.values())) > s.rto:                   # (they stand in the order in which they were sent. Only when nothing is there to be read: this program may have been kept from running)
                late = [i for i, t in air.items() if now - t > s.rto]; again += late; s.win = MOST / 2; s.rto = min(4.0, 1.5 * s.rto); vain += 1
                for i in late: del air[i]; twice[i] = 1
                if vain >= 16: return False
            while r:
                try: d = s.new.recv(65536)
                except BlockingIOError: break
                vain = 0
                for q, l in struct.iter_unpack('<HI', d):
                    i = (l >> 4) - a
                    if q != s.no or not 0 <= i < n or here[i]: continue
                    here[i] = 1; left -= 1; t = air.pop(i, None)
                    if t and not twice[i]: s.rto += (max(0.005, min(4.0, 4 * (now - t))) - s.rto) / 8                # (asked twice: nobody knows which question this answers)
                    if s.win < MOST: s.win = min(MOST, s.win + 1 / s.win)
        return True

    def serve(s, c, a, n, to, src):
        """the whole answer for the web client c"""
        e = a + n; first = True; m = memoryview(s.m); c.setsockopt(socket.SOL_SOCKET, socket.SO_SNDTIMEO, struct.pack('ll', 120, 0))      # (not settimeout: that would change the socket for the server, too)
        s.k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try: s.k.bind((src, 0))                                                            # (from the address of the server: the FPGA sends everything, the disk's packets too, to the sender of the last packet)
        except OSError: s.k.close(); return 'none'                                         # (it is not there: the cable is out)
        try:
            while a < e:
                k = min(e, (a | N - 1) + 1) - a
                if not s.part(a, k, to): return 'none' if first else 'cut'
                if first: c.sendall(f'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {512 * n}\r\n\r\n'.encode()); first = False
                o = 4096 + 512 * (a % N); c.sendall(m[o:o + 512 * k]); a += k
            return 'done'
        except OSError: return 'cut'                                                       # (the client is gone, or does not read)
        finally: s.k.close(); c.setsockopt(socket.SOL_SOCKET, socket.SO_SNDTIMEO, struct.pack('ll', 0, 0))


def main():
    signal.signal(signal.SIGINT, signal.SIG_IGN); ctl = socket.socket(fileno=os.dup(0)); _, f, _, _ = socket.recv_fds(ctl, 16, 2)                 # (Ctrl-C goes to all programs of the terminal: the server has to do something first)
    if len(f) < 2: return
    from ku5_server import prompt
    prompt(); m = mmap.mmap(f[0], 0); new = socket.socket(fileno=f[1]); new.setblocking(False); r = Reader(ctl, m, new); ctl.sendall(b'ready')           # (a round is short, and there are thousands: on a busy computer each would wait for its turn)
    while True:
        d, f, _, _ = socket.recv_fds(ctl, 4096, 1)
        if not d: return
        q = json.loads(d); c = socket.socket(fileno=f[0])
        try: x = r.serve(c, q['line'] >> 4, q['n'], tuple(q['to']), q['from'])
        except OSError: x = 'cut'
        c.close(); ctl.sendall(x.encode())


if __name__ == '__main__': main()
