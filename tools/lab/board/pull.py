"""pull.py <out.img>: read the whole disk (image + overlay) from my running UDP server and store it as a flat image"""
import sys; sys.path.insert(0, '/tmp/ku5/board/'); from hostip import hostip
import sys,socket,struct,select,time,importlib.util,os
sp=importlib.util.spec_from_file_location('u','/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_udp_server.py'); u=importlib.util.module_from_spec(sp); sp.loader.exec_module(u)
base='/tmp/ku5/board/img/board.img'; N=os.path.getsize(base)//4096; out=open(sys.argv[1],'wb'); out.truncate(N*4096)
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET,socket.SO_RCVBUF,4<<20); s.bind((hostip(),0)); port=[int(x) for x in os.environ.get('P','0').split()][0] or None
dst=(hostip(),port or u.PORT if hasattr(u,'PORT') else port); W=24; pend={}; nxt=0; done=0; t0=time.time(); got={}
def req(b): s.sendto(struct.pack(u.HDR_FMT,u.MAGIC,u.T_RD_REQ,0,b&0xffff,b*8,0),dst); pend[b]=time.time()
while done<N:
    while nxt<N and len(pend)<W: req(nxt); nxt+=1
    r,_,_=select.select([s],[],[],0.1)
    if r:
        d=s.recv(2048); m,pt,sub,seq,lba,fl=struct.unpack_from(u.HDR_FMT,d,0)
        if m==u.MAGIC and pt==u.T_RD_DATA and (b:=lba//8) in pend:
            g=got.setdefault(b,{}); g[sub]=d[u.HDR_SZ:u.HDR_SZ+1024]
            if len(g)==4: out.seek(b*4096); out.write(b''.join(g[k] for k in range(4))); del got[b],pend[b]; done+=1
    now=time.time()
    for b,t in list(pend.items()):
        if now-t>0.5: got.pop(b,None); req(b)
    if done and done%100000==0: print(done,'/',N,'%.0fs'%(now-t0),flush=True); done+=0
print('read',done,'blocks in %.0f s'%(time.time()-t0))
