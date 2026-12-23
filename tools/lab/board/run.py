import sys,time
from bd import B
def start(cmd,b=None):
    b=b or B(); b.key('Escape',delay=0.4); b.key('ControlLeft','Escape',delay=1.0); b.key('KeyR',delay=1.2); b.type(cmd+'\n',0.02)
if __name__=='__main__': start(' '.join(sys.argv[1:]))
