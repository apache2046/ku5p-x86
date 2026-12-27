"""guestfile.py IMAGE.img PATH...: text files from drive C: of a disk that runs on the board now (image and what the PC has written, .cow), e.g. guestfile.py img/n27135901.img D/FLIPRUN.TXT; a path that ends with / is listed. NT writes files back after some seconds"""
import os, struct, subprocess, sys, tempfile
img = os.path.abspath(sys.argv[1]); cow = img[:-4] + '.cow'; E = dict(os.environ, MTOOLS_SKIP_CHECK='1'); t = tempfile.mkdtemp(dir=os.path.dirname(img)); w = t + '/d.img'
try:
    subprocess.run(['cp', '-c', img, w], check=True); b = open(cow, 'rb').read() if os.path.exists(cow) else b''
    with open(w, 'r+b') as f:
        for i in range(len(b) // 516): f.seek(struct.unpack('<I', b[i * 516:i * 516 + 4])[0] * 512); f.write(b[i * 516 + 4:i * 516 + 516])
    for p in sys.argv[2:]: r = subprocess.run(['mdir' if p.endswith('/') else 'mtype', '-i', w + '@@32256', '::/' + p], env=E, capture_output=True); print(f'--- {p}'); print((r.stdout or r.stderr).decode('gbk', 'replace').strip())
finally: os.path.exists(w) and os.remove(w); os.rmdir(t)
