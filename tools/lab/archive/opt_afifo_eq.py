#!/usr/bin/env python3
"""opt_afifo_eq.py [workdir] - check of a proposed change of vid_afifo (soc/vid_mem_port.sv; nothing in soc/ is changed): the free entry is written in every clock while the FIFO is not full, only the pointers wait for 'we'.
Two unrelated clocks, random writes and reads; full, count and empty are compared always, the data whenever the FIFO is not empty, and against a queue. A planted defect (writing also when full) shows that the check can fail."""
import os, re, subprocess, sys, tempfile
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))); TMP = tempfile.TemporaryDirectory(prefix='opt_'); D = sys.argv[1] if len(sys.argv) > 1 else TMP.name
os.makedirs(D, exist_ok=True); t = open(R + '/soc/vid_mem_port.sv').read(); m = t[t.index('module vid_afifo #('):]; m = m[:m.index('endmodule') + 9] + '\n'
A = '    if (we) mem[wp[LD-1:0]] <= wd;\n'; assert m.count(A) == 1; open(D + '/orig.sv', 'w').write(m)
TB = '''`timescale 1ns/1ps
module tb;
  logic wclk = 0, rclk = 0, wrst = 1, rrst = 1, we = 0, re = 0; logic [307:0] wd = '0, rda, rdb; logic fa, fb, ea, eb; logic [4:0] ca, cb;
  vid_afifo #(.W(308), .LD(4)) a (.wclk, .wrst, .we, .wd, .full(fa), .wcnt(ca), .rclk, .rrst, .re, .rd(rda), .empty(ea));
  afifo_new #(.W(308), .LD(4)) b (.wclk, .wrst, .we, .wd, .full(fb), .wcnt(cb), .rclk, .rrst, .re, .rd(rdb), .empty(eb));
  always #3.0415 wclk = !wclk;
  always #2.0    rclk = !rclk;
  int bad = 0, nw = 0, nr = 0, nfull = 0, m = 0; logic [307:0] q [$];
  always @(negedge wclk) begin if ($urandom_range(0, 499) == 0) m = $urandom_range(0, 3); for (int i = 0; i < 10; i++) wd[i*32 -: 32] = $urandom; #0.1; we = !wrst && !fa && ($urandom_range(0, 7) < (m == 0 ? 1 : m == 1 ? 4 : 8)); if (fa) nfull++; end
  always @(posedge wclk) if (we) begin q.push_back(wd); nw++; end
  always @(negedge rclk) begin re = !rrst && !ea && ($urandom_range(0, 7) < (m == 3 ? 1 : m == 2 ? 4 : 7)); #0.1; if (fa != fb || ca != cb || ea != eb || (!ea && (rda != rdb || rdb != q[0]))) bad++; if (re) begin void'(q.pop_front()); nr++; end end
  initial begin #50 wrst = 0; rrst = 0; #20000000; $display("writes %0d, reads %0d, clocks full %0d: %0d differences", nw, nr, nfull, bad); $finish; end
endmodule
'''.replace('wd[i*32 -: 32]', 'wd[(i*32 > 307-31 ? 276 : i*32) +: 32]')
open(D + '/tb.sv', 'w').write(TB)
for k, (name, c) in enumerate((('change', '!full'), ('planted defect', "1'b1"))):
  open(D + '/new.sv', 'w').write(m.replace('module vid_afifo #(', 'module afifo_new #(').replace(A, '    if (%s) mem[wp[LD-1:0]] <= wd;\n' % c))
  r = subprocess.run(['nice', '-n', '15', 'verilator', '--binary', '-j', '2', '--timing', '-DSIMULATION', '-Wno-fatal', '-Wno-lint', '-Wno-style', 'tb.sv', 'orig.sv', 'new.sv', '--top-module', 'tb', '-Mdir', 'o%d' % k, '-o', 'tb'], cwd=D, capture_output=True, text=True)
  if r.returncode: sys.exit(r.stderr[-1500:])
  for seed in ((1, 2, 3) if k == 0 else (1,)):
    x = subprocess.run(['nice', '-n', '15', './o%d/tb' % k, '+verilator+seed+%d' % seed], cwd=D, capture_output=True, text=True); l = [l for l in x.stdout.split('\n') if 'writes' in l]
    print('%-15s seed %d: %s' % (name, seed, l[0] if l else (x.stdout + x.stderr)[-300:]), flush=True)
