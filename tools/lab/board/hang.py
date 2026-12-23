"""hang.py <n> <cmd...>: boot is done; start the program in a DOS box and watch the retired-instruction counter; report a hang with the X-ray"""
import sys,time,re,subprocess
import sc,run
P='/Volumes/ext_data/github/XCKU5P/ku5p-x86-claude/tools/ku5_jtag_probe.py'; T=float(sys.argv[1]); cmd=sys.argv[2:]
def ret(): 
    o=subprocess.run(['python3','-B',P,'--dump'],capture_output=True,text=True).stdout; m=re.search(r'ret_insns=([\d,]+)',o); return int(m[1].replace(',','')) if m else None
b=sc.b; run.start('command',b); time.sleep(2.5)
for c in cmd: b.type(c+'\n',0.03); time.sleep(0.6)
t0=time.time(); last=ret(); same=0
while time.time()-t0<T:
    time.sleep(2.0); r=ret(); same=same+1 if r==last else 0; last=r
    if same>=3:
        print('HANG after %.0f s, retired %s'%(time.time()-t0,r)); print(subprocess.run(['python3','-B',P,'--xray'],capture_output=True,text=True).stdout); sys.exit(1)
print('no hang in %.0f s, retired %s'%(T,last))
