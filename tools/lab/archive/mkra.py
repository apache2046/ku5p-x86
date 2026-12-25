"""mkra.py <out.ini> [seed]: a Red Alert mission file made from scratch: two large armies attack each other around the start view (own data, no game files used)"""
import sys,random,base64,struct
out=sys.argv[1]; rng=random.Random(int(sys.argv[2]) if len(sys.argv)>2 else 7); W=128; X0,Y0,MW,MH=34,34,60,60; CX,CY=X0+MW//2,Y0+MH//2
def lcw(b):   # runs and literals only
    o=bytearray(); i=0; lit=bytearray()
    def flush():
        while lit: n=min(63,len(lit)); o.append(0x80|n); o.extend(lit[:n]); del lit[:n]
    while i<len(b):
        j=i
        while j<len(b) and b[j]==b[i] and j-i<65000: j+=1
        if j-i>4: flush(); o.extend(bytes([0xfe])+struct.pack('<H',j-i)+bytes([b[i]])); i=j
        else: lit.append(b[i]); i+=1
    flush(); o.append(0x80); return bytes(o)
def pack(b):
    r=b''
    for i in range(0,len(b),8192): c=lcw(b[i:i+8192]); r+=struct.pack('<HH',len(c),len(b[i:i+8192]))+c
    s=base64.b64encode(r).decode(); return [f'{k+1}={s[p:p+70]}' for k,p in enumerate(range(0,len(s),70))]
cell=lambda x,y: y*W+x
ov=bytearray(b'\xff'*W*W); used=set(); terr=[]
for _ in range(9):   # ore fields
    a,b=rng.randrange(X0+3,X0+MW-6),rng.randrange(Y0+3,Y0+MH-6)
    for y in range(b,b+rng.randrange(2,5)):
        for x in range(a,a+rng.randrange(2,6)): ov[cell(x,y)]=rng.choice([5,6,7,8])
for _ in range(70):  # trees
    x,y=rng.randrange(X0+2,X0+MW-3),rng.randrange(Y0+2,Y0+MH-3)
    if abs(x-CX)<4 and abs(y-CY)<4 or any((x+i,y+j) in used for i in(-1,0,1) for j in(-1,0,1)): continue
    terr.append(f'{cell(x,y)}='+rng.choice(['T01','T02','T03','T05','T06','T07','T08','T16','T17'])); used|={(x,y),(x+1,y),(x,y+1),(x+1,y+1)}
VG=['1TNK','2TNK','2TNK','JEEP','ARTY','APC']; VU=['3TNK','3TNK','4TNK','V2RL','3TNK','4TNK']; IG=['E1','E1','E3','E3','E1']; IU=['E1','E2','E4','E2','E1']
units=[]; inf=[]
def free(x,y): return X0+1<x<X0+MW-2 and Y0+1<y<Y0+MH-2 and (x,y) not in used
def put(house,vt,it,side,nv,ni):
    k=0; t=0
    while k<nv and t<20000:      # vehicles: each side its half, density highest at the front line through the start view
        t+=1; x=CX+rng.randrange(-22,23); y=CY+side*(2+int(abs(rng.gauss(0,8))))
        if free(x,y): used.add((x,y)); units.append(f'{len(units)}={house},{rng.choice(vt)},256,{cell(x,y)},{128 if side<0 else 0},Hunt,None'); k+=1
    k=0; t=0
    while k<ni and t<20000:
        t+=1; x=CX+rng.randrange(-20,21); y=CY+side*(1+int(abs(rng.gauss(0,7))))
        if free(x,y):
            used.add((x,y)); s=rng.randrange(3,6)
            for q in range(s): inf.append(f'{len(inf)}={house},{rng.choice(it)},256,{cell(x,y)},{q},Hunt,{128 if side<0 else 0},None'); k+=1
put('USSR',VU,IU,-1,120,170); put('Greece',VG,IG,1,150,190)
L=['[Basic]','Name=Battle','Intro=<none>','Brief=<none>','Win=<none>','Lose=<none>','Action=<none>','Player=Greece','Theme=No theme','CarryOverMoney=0','ToCarryOver=no','ToInherit=no','TimerInherit=no','CivEvac=no','NewINIFormat=3','CarryOverCap=0','EndOfGame=no','NoSpyPlane=yes','SkipScore=no','OneTimeOnly=no','SkipMapSelect=no','Official=yes','FillSilos=no','TruckCrate=no','Percent=0','',
 '[Map]','Theater=TEMPERATE',f'X={X0}',f'Y={Y0}',f'Width={MW}',f'Height={MH}','','[MapPack]',*pack(b'\xff'*(2*W*W)+b'\0'*(W*W)),'','[OverlayPack]',*pack(bytes(ov)),'','[TERRAIN]',*terr,'','[UNITS]',*units,'','[INFANTRY]',*inf,'','[STRUCTURES]','','[Waypoints]',f'98={cell(CX,CY)}',f'0={cell(CX,CY)}','',
 '[Greece]','Allies=Greece,England,GoodGuy,France','Edge=South','Credits=0','','[USSR]','Allies=USSR,Ukraine,BadGuy','Edge=North','Credits=0','IQ=0','','[Briefing]','1=Two large armies.','']
open(out,'wb').write('\r\n'.join(L).encode()+b'\r\n'); print(out,len(units),'vehicles',len(inf),'infantry')
