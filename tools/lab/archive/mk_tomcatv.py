"""mk_tomcatv.py: the grid sweep of the tomcatv-like program as a program without an operating system, any number of columns (hunt for the wrong reciprocal of v6.4)"""
import re
E='/tmp/ku5/era/src/port/tomcat/'
t=open(E+'gridgen.f').read()
t=t.replace("subroutine gsweep(n, rx, ry)","subroutine gsweep(n, m, rx, ry)").replace("integer n, i, j\n      double precision rx","integer n, m, i, j\n      double precision rx")
a,b=t.split("      subroutine gsweep",1); b,c=b.split("      subroutine gresult",1)
b=b.replace("do 20 j = 2, n-1","do 20 j = 2, m-1").replace("do 40 j = 2, n-1","do 40 j = 2, m-1").replace("do 70 j = 3, n-1","do 70 j = 3, m-1").replace("qx(i,n-1) = qx(i,n-1)*di(i,n-1)","qx(i,m-1) = qx(i,m-1)*di(i,m-1)").replace("qy(i,n-1) = qy(i,n-1)*di(i,n-1)","qy(i,m-1) = qy(i,m-1)*di(i,m-1)").replace("do 100 j = n-2, 2, -1","do 100 j = m-2, 2, -1").replace("do 120 j = 2, n-1","do 120 j = 2, m-1")
open('gs.f','w').write("      subroutine gsweep"+b)
open('grid.inc','w').write(open(E+'grid.inc').read().replace("nd = 513)","nd = 513, md = @M@)").replace("(nd,nd)","(nd,md)"))
