import sys,time
from bd import B
def start(cmd,b=None):
    # (Windows key and R: in the Start menu the R was sometimes only a selection, not a click)
    b=b or B(); b.key('Escape',delay=0.4); b.key('MetaLeft', 'KeyR', delay=1.2); b.type(cmd+'\n',0.02)
if __name__=='__main__': start(' '.join(sys.argv[1:]))
