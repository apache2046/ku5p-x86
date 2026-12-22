// Programs the CRTC values that the Win98 S3 driver wrote on the board (modes.txt, read back by a DirectDraw test program)
// and counts the displayed columns. 16-bit modes: two dots per pixel, the DAC's high-colour command is not set here.
#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
static Vtop* d; static void tick(){ d->clk=0; d->eval(); d->clk=1; d->eval(); }
static void out(int p,int v){ d->io_a=p; d->io_wdata=v; d->io_wr=1; tick(); d->io_wr=0; tick(); tick(); }
int main(int argc,char**argv){ Verilated::commandArgs(argc,argv);
  std::ifstream f(argv[1]); std::string ln; int bad=0;
  while(std::getline(f,ln)){ int k,w,h,b,pit; unsigned misc; if(sscanf(ln.c_str(),"mode %d: %d x %d x %d pitch %d lock %*x misc %x",&k,&w,&h,&b,&pit,&misc)!=6) continue;
    std::map<int,int> R; auto p=ln.find(" CR "); std::istringstream s(ln.substr(p+4)); std::string t; while(s>>t){ int a,v; if(sscanf(t.c_str(),"%x:%x",&a,&v)==2) R[a]=v; }
    d=new Vtop; d->rst=1; d->io_wr=0; d->cfg_wr=0; for(int i=0;i<20;i++) tick(); d->rst=0; tick(); d->cfg_a=4; d->cfg_wdata=3; d->cfg_wr=1; tick(); d->cfg_wr=0; tick();
    out(0x3c2,misc); int sq[5]={3,1,15,0,14}; for(int i=0;i<5;i++){ out(0x3c4,i); out(0x3c5,sq[i]); } int gc[9]={0,0,0,0,0,0x40,5,15,255}; for(int i=0;i<9;i++){ out(0x3ce,i); out(0x3cf,gc[i]); }
    out(0x3d4,0x11); out(0x3d5,R[0x11]&0x7f); out(0x3d4,0x38); out(0x3d5,0x48); out(0x3d4,0x39); out(0x3d5,0xa5);
    for(auto&x:R) if(x.first!=0x11&&x.first!=0x38&&x.first!=0x39&&x.first!=0x36&&x.first!=0x37&&x.first!=0x30&&x.first!=0x2d&&x.first!=0x2e&&x.first!=0x2f){ out(0x3d4,x.first); out(0x3d5,x.second); } out(0x3d4,0x11); out(0x3d5,R[0x11]);
    int cur=0,lines=0,frames=0; std::map<int,int> W; bool pa=false,pv=false; std::map<int,int> H;
    for(long c=0;c<40000000&&frames<3;c++){ tick(); if(!d->ce) continue; if(d->active) cur++; else if(pa){ if(frames) W[cur]++; lines++; cur=0; } pa=d->active; if(d->vs&&!pv){ if(frames) H[lines]++; lines=0; frames++; } pv=d->vs; }
    int ww=0,n=0; for(auto&x:W) if(x.second>n) n=x.second, ww=x.first; int hh=H.empty()?0:H.begin()->first; bool ok=ww==w*(b==16?2:1); bad+=!ok; printf("mode %2d %4dx%-4dx%-2d  CR01=%02x CR02=%02x  shown %4d dots, %d lines %s\n",k,w,h,b,R[1],R[2],ww,hh,ok?"":"<== WRONG WIDTH"); delete d; }
  printf("%d wrong\n",bad); return bad!=0; }
