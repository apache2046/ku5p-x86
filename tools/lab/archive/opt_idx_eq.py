#!/usr/bin/env python3
"""opt_idx_eq.py [workdir] - the address enters the index of all six tagged predictor tables (rtl/bpu.sv fold_idx1..6) only as one common XOR term of 14 bits, pcx(pc) = {pc[13:12]^pc[1:0], pc[11:0]^pc[23:12]}:
checked with the functions of the RTL on 2 million random addresses and histories. So the uop cache can make pcx for each way beside the tag compare, and the way selects last."""
import os, re, subprocess, sys, tempfile
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))); TMP = tempfile.TemporaryDirectory(prefix='opt_'); D = sys.argv[1] if len(sys.argv) > 1 else TMP.name
os.makedirs(D, exist_ok=True); t = open(R + '/rtl/bpu.sv').read(); G = re.search(r'GHR_BITS\s*=\s*(\d+)', open(R + '/rtl/x86_k62_pkg.sv').read())[1]
f = re.findall(r'  function automatic logic \[TAGE_BITS-1:0\] fold_idx\d.*?endfunction\n', t, re.S); assert len(f) == 6 and re.search(r'TAGE_BITS = 14;', t)
s = 'module tb;\n  localparam int GHR_BITS = %s, PHR_BITS = 24, TAGE_BITS = 14;\n' % G + ''.join(f) + '''
  function automatic logic [13:0] pcx(input logic [31:0] pc); return {pc[13:12] ^ pc[1:0], pc[11:0] ^ pc[23:12]}; endfunction
  logic [31:0] pc; logic [GHR_BITS-1:0] h; logic [PHR_BITS-1:0] p; int bad = 0, ctl = 0;
  initial begin
    for (int n = 0; n < 2000000; n++) begin
      pc = $urandom; p = PHR_BITS'($urandom); for (int i = 0; i < GHR_BITS; i += 32) h = (h << 32) | GHR_BITS'($urandom);
''' + ''.join("      if (fold_idx%d(pc, h, p) != (pcx(pc) ^ fold_idx%d(32'd0, h, p))) bad++;\n" % (i, i) for i in range(1, 7)) + '''      if (fold_idx3(pc, h, p) != (pcx(pc ^ 32'h40) ^ fold_idx3(32'd0, h, p))) ctl++;
    end
    $display("2000000 random addresses and histories, 6 tables: %0d differences (control with one wrong address bit: %0d)", bad, ctl); $finish;
  end
endmodule
'''
open(D + '/tb.sv', 'w').write(s)
r = subprocess.run(['nice', '-n', '15', 'verilator', '--binary', '-j', '2', '-Wno-fatal', '-Wno-lint', '-Wno-style', 'tb.sv', '-o', 'tb'], cwd=D, capture_output=True, text=True)
if r.returncode: sys.exit(r.stderr[-1500:])
print([l for l in subprocess.run(['nice', '-n', '15', './obj_dir/tb'], cwd=D, capture_output=True, text=True).stdout.split('\n') if 'differences' in l][0])
