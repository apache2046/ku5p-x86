"""bd.py — thin client for the KU5 UDP server's web API (keys, mouse, screenshots)"""
import json,sys,time,urllib.request
class B:
    def __init__(s,port=8652): s.u=f'http://127.0.0.1:{port}'
    def post(s,p,o): return urllib.request.urlopen(urllib.request.Request(s.u+p,json.dumps(o).encode(),{'Content-Type':'application/json'}),timeout=20).read()
    def key(s,*k,delay=0.3,hold=0.05): s.post('/hotkey',{'keys':list(k),'hold':hold}); time.sleep(delay)
    def type(s,t,delay=0.035): s.post('/type',{'text':t,'delay':delay})
    def mouse(s,dx,dy,**k): s.post('/mouse',dict(dx=dx,dy=dy,**k))
    SC=2.0                                       # screen pixels per mouse count (checked with mcal.py)
    def move(s,x,y):
        s.mouse(0,0,reset_corner=True); time.sleep(0.05); dx,dy=round(x/s.SC),round(y/s.SC)
        while dx>0 or dy>0: a,c=min(3,dx),min(3,dy); s.mouse(a,c); dx-=a; dy-=c
    def click(s,x,y,double=False,btn=1):
        s.move(x,y); time.sleep(0.15); s.mouse(0,0,**({'double_click':True} if double else {'click':True,'click_btn':btn}))
    def snap(s,f):
        for _ in range(4):
            try:
                r=urllib.request.urlopen(s.u+'/screenshot.png',timeout=15); d=r.read()
                if d[:4]==b'\x89PNG': open(f,'wb').write(d); return r.headers.get('X-FB-Width'),r.headers.get('X-FB-Height')
            except Exception as e: err=e
            time.sleep(0.5)
        print('no frame',err)
    def stat(s): return json.loads(urllib.request.urlopen(s.u+'/stat',timeout=5).read())
