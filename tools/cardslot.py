#!/usr/bin/env python3
"""
cardslot.py N disk.img: one disk of a card made by mkcard.py gets new contents, the others and the menu stay as they are. The card is in the slot of the FPGA board, the bitstream of the card tool is
in the FPGA (see ku5_card.py). The image must be exactly as large as the place. Only blocks of 256 KB that differ are written; then the whole place is compared.
  --look: say how much differs, write nothing
"""
import os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ku5_card as K
def main():
    a = [x for x in sys.argv[1:] if x != '--look']
    if len(a) != 2 or not a[0].isdigit() or a[1].startswith('/dev/') or not os.path.isfile(a[1]): sys.exit(__doc__)
    n, path, look = int(a[0]), a[1], '--look' in sys.argv; b = K.Board(); c = K.Card(b); b.first(20.0); c.start(K.MHZ50); h = K.disks(bytes(c.read(0, 2)[512:]))
    if h is None: sys.exit('this card was not made by mkcard.py')
    if not 1 <= n <= len(h[2]): sys.exit(f'the card has {len(h[2])} disks')
    name, first, sectors = h[2][n - 1]; size = os.path.getsize(path); print(f'disk {n}: {name}, from sector {first}, {sectors / 2048:.0f} MB', flush=True)
    if size != sectors * 512: sys.exit(f'{path} has {size / 1048576:.2f} MB: not the size of this place')
    P = 512; w = 0; show = K.Show('looking' if look else 'writing', size)                          # sectors of a block
    with open(path, 'rb') as f:
        for q in range(0, sectors, K.CHUNK // 512):
            d = f.read(K.CHUNK); r = c.read(first + q, len(d) // 512)
            if d != r:
                for j in range(0, len(d), P * 512):
                    x = d[j:j + P * 512]
                    if x != r[j:j + P * 512]: w += len(x); look or c.write(first + q + j // 512, x)
            show((q * 512) + len(d))
    print(f'{w / 1048576:.1f} MB differ' + ('' if look else ' and were written'), flush=True)
    if look: return
    bad = 0; show = K.Show('comparing', size)
    with open(path, 'rb') as f:
        for q in range(0, sectors, K.CHUNK // 512): d = f.read(K.CHUNK); bad += d != c.read(first + q, len(d) // 512); show(q * 512 + len(d))
    K.result(not bad, f'disk {n} written and compared')
if __name__ == '__main__':
    try: main()
    except K.CardError as e: sys.exit(f'RESULT: FAILED: {e}')
