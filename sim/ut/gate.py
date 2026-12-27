#!/usr/bin/env python3
"""
Does the synthesized circuit do what the source says? The module is synthesized alone with the options of the board build (Vivado 2025.2 in its container), written
as a netlist of LUTs, flip-flops and DSP blocks, and the test bench of the module runs on the netlist instead of the source.
(Reason: Vivado 2025.2 made two wrong DSP cascades of the address sums in s3_accel; every simulation of the source was right, the picture on the board was not.
And it left out three bytes of every register of the Voodoo's register file when a byte-written memory stood in the same module.)
voodoo_card: the netlist runs beside the source in sim/voodoo_bench.sv, every pin compared in every clock, with the scenes and random programs of sim/tb_voodoo_bench.cpp.

  python3 sim/ut/gate.py [s3_accel | voodoo_card] [--vm vivado] [--tree DIR] [--commands 3000] [--seeds 4] [--net DIR: a netlist that is there already, net.v and uni/]
"""
import argparse, concurrent.futures as cf, glob, os, re, shutil, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
VD = ['soc/vid_mem_port.sv'] + re.findall(r'\$\{repo\}/(soc/v(?:endor/zsst|oodoo)/\S+?\.sv)', open(ROOT + '/fpga/build_ku5p_pc.tcl').read())
M = {'voodoo_card': dict(src=VD, top='voodoo_bench', tb=['sim/voodoo_bench.sv', 'sim/tb_voodoo_bench.cpp']),
     's3_accel': dict(src=['soc/vendor/s3/s3_accel.sv'], top='top_model', tb=['soc/sim/s3_accel_cmp/top_model.sv', 'soc/sim/s3_accel_cmp/tb_model.cpp'])}
UNI = 'LUT1 LUT2 LUT3 LUT4 LUT5 LUT6 LUT6_2 FDRE FDSE FDCE FDPE CARRY8 DSP48E2 MUXF7 MUXF8 MUXF9 GND VCC RAM32M RAM32M16 RAM32X1D RAM64M8 RAM64X1D SRL16E SRLC32E INV BUF RAM64M RAMB36E2 RAMB18E2'.split()

FF = '''`timescale 1ps/1ps
module %(n)s #(parameter [0:0] INIT = 1'b%(v)d, parameter [0:0] IS_C_INVERTED = 1'b0, parameter [0:0] IS_D_INVERTED = 1'b0, parameter [0:0] IS_%(r)s_INVERTED = 1'b0) (output reg Q, input C, input CE, input D, input %(r)s);
  initial Q = INIT;
  always @(posedge C) if (%(r)s ^ IS_%(r)s_INVERTED) Q <= 1'b%(v)d; else if (CE) Q <= D ^ IS_D_INVERTED;
endmodule
'''

FFA = FF.replace('always @(posedge C) if', 'wire r = %(r)s ^ IS_%(r)s_INVERTED;\n  always @(posedge C or posedge r) if').replace('if (%(r)s ^ IS_%(r)s_INVERTED)', 'if (r)')

CARRY = '''`timescale 1ps/1ps
module CARRY8 #(parameter CARRY_TYPE = "SINGLE_CY8") (output [7:0] CO, output [7:0] O, input CI, input CI_TOP, input [7:0] DI, input [7:0] S);
  wire [3:0] lo, hi;                            // carries out of the stages
  assign lo[0] = S[0] ? CI : DI[0]; assign lo[1] = S[1] ? lo[0] : DI[1]; assign lo[2] = S[2] ? lo[1] : DI[2]; assign lo[3] = S[3] ? lo[2] : DI[3];
  wire ci4 = (CARRY_TYPE == "DUAL_CY4") ? CI_TOP : lo[3];
  assign hi[0] = S[4] ? ci4 : DI[4]; assign hi[1] = S[5] ? hi[0] : DI[5]; assign hi[2] = S[6] ? hi[1] : DI[6]; assign hi[3] = S[7] ? hi[2] : DI[7];
  assign CO = {hi, lo}; assign O = S ^ {hi[2:0], ci4, lo[2:0], CI};
endmodule
'''

RAM32 = '''`timescale 1ps/1ps
module RAM32M16 #(parameter [63:0] INIT_A = 0, INIT_B = 0, INIT_C = 0, INIT_D = 0, INIT_E = 0, INIT_F = 0, INIT_G = 0, INIT_H = 0, parameter [0:0] IS_WCLK_INVERTED = 0)
  (output [1:0] DOA, DOB, DOC, DOD, DOE, DOF, DOG, DOH, input [4:0] ADDRA, ADDRB, ADDRC, ADDRD, ADDRE, ADDRF, ADDRG, ADDRH, input [1:0] DIA, DIB, DIC, DID, DIE, DIF, DIG, DIH, input WCLK, WE);
  reg [1:0] a [0:31], b [0:31], c [0:31], d [0:31], e [0:31], f [0:31], g [0:31], h [0:31]; integer i;
  initial for (i = 0; i < 32; i = i + 1) begin a[i] = INIT_A[2*i +: 2]; b[i] = INIT_B[2*i +: 2]; c[i] = INIT_C[2*i +: 2]; d[i] = INIT_D[2*i +: 2]; e[i] = INIT_E[2*i +: 2]; f[i] = INIT_F[2*i +: 2]; g[i] = INIT_G[2*i +: 2]; h[i] = INIT_H[2*i +: 2]; end
  always @(posedge WCLK) if (WE) begin a[ADDRH] <= DIA; b[ADDRH] <= DIB; c[ADDRH] <= DIC; d[ADDRH] <= DID; e[ADDRH] <= DIE; f[ADDRH] <= DIF; g[ADDRH] <= DIG; h[ADDRH] <= DIH; end
  assign DOA = a[ADDRA], DOB = b[ADDRB], DOC = c[ADDRC], DOD = d[ADDRD], DOE = e[ADDRE], DOF = f[ADDRF], DOG = g[ADDRG], DOH = h[ADDRH];
endmodule
'''

RAM64 = '''`timescale 1ps/1ps
module RAM64M8 #(parameter [63:0] INIT_A = 0, INIT_B = 0, INIT_C = 0, INIT_D = 0, INIT_E = 0, INIT_F = 0, INIT_G = 0, INIT_H = 0, parameter [0:0] IS_WCLK_INVERTED = 0)
  (output DOA, DOB, DOC, DOD, DOE, DOF, DOG, DOH, input [5:0] ADDRA, ADDRB, ADDRC, ADDRD, ADDRE, ADDRF, ADDRG, ADDRH, input DIA, DIB, DIC, DID, DIE, DIF, DIG, DIH, input WCLK, WE);
  reg [63:0] a = INIT_A, b = INIT_B, c = INIT_C, d = INIT_D, e = INIT_E, f = INIT_F, g = INIT_G, h = INIT_H;
  always @(posedge WCLK) if (WE) begin a[ADDRH] <= DIA; b[ADDRH] <= DIB; c[ADDRH] <= DIC; d[ADDRH] <= DID; e[ADDRH] <= DIE; f[ADDRH] <= DIF; g[ADDRH] <= DIG; h[ADDRH] <= DIH; end
  assign DOA = a[ADDRA], DOB = b[ADDRB], DOC = c[ADDRC], DOD = d[ADDRD], DOE = e[ADDRE], DOF = f[ADDRF], DOG = g[ADDRG], DOH = h[ADDRH];
endmodule
'''


def ramb():
    """sim/ut/RAMB_E2.v with the long lists of first contents written out"""
    t = open(ROOT + '/sim/ut/RAMB_E2.v').read()
    for k, n, q in (('36', 128, 16), ('18', 64, 8)):
        I = [f'INIT_{i:02X}' for i in range(n)]; Q = [f'INITP_{i:02X}' for i in range(q)]
        t = t.replace(f'@I{k}@', ', '.join(x + ' = 0' for x in I)).replace(f'@P{k}@', ', '.join(x + ' = 0' for x in Q)).replace(f'@D{k}@', ', '.join(reversed(I))).replace(f'@Q{k}@', ', '.join(reversed(Q)))
    return t


def main():
    ap = argparse.ArgumentParser(); ap.add_argument('module', nargs='?', default='s3_accel', choices=list(M)); ap.add_argument('--vm', default='vivado2025'); ap.add_argument('--tree', default=ROOT); ap.add_argument('--commands', default='3000'); ap.add_argument('--seeds', type=int, default=4); ap.add_argument('--netlist', action='store_true', help='the netlist of the last run'); ap.add_argument('--net')
    a = ap.parse_args(); m = M[a.module]; tag = 'gate_' + a.module; D = f'{ROOT}/.build/{tag}/fpga'; t0 = time.time()
    if a.net: return run(a, m, a.net)
    if a.netlist: return run(a, m, D)
    shutil.rmtree(os.path.dirname(D), ignore_errors=True); os.makedirs(D + '/uni')
    for f in m['src']: shutil.copy(f'{a.tree}/{f}', D)
    names = ' '.join(os.path.basename(f) for f in m['src'])
    open(D + '/run.tcl', 'w').write(f'''create_project -in_memory -part xcku5p-ffvb676-2-i
read_verilog -sv {{{names}}}
synth_design -top {a.module} -part xcku5p-ffvb676-2-i -mode out_of_context -directive AreaOptimized_high -flatten_hierarchy rebuilt -no_timing_driven
opt_design -directive ExploreArea -quiet
source dsp_check.tcl
puts ">>> [llength [get_cells -hier -filter {{REF_NAME =~ LUT*}}]] LUTs, [llength [get_cells -hier -filter {{REF_NAME == DSP48E2}}]] DSP blocks"
write_verilog -force -mode funcsim net.v
foreach f {{{' '.join(UNI)}}} {{ catch {{ file copy -force /opt/Xilinx/2025.2/Vivado/data/verilog/src/unisims/$f.v uni/ }} }}
puts ">>> done"
'''); shutil.copy(ROOT + '/fpga/dsp_check.tcl', D)
    subprocess.run([ROOT + '/fpga/snap_build.sh', tag], cwd=ROOT, env={**os.environ, 'VM': a.vm, 'TCL': 'run.tcl', 'NOSNAP': '1'}, capture_output=True, text=True); log = open(f'{ROOT}/.build/{tag}/vivado_run.log', errors='replace').read()
    print('\n'.join('  ' + l for l in log.split('\n') if l.startswith(('>>>', 'ERROR', 'exit')))); print(f'  synthesis {time.time() - t0:.0f} s')
    if '>>> done' not in log: print('!!! no netlist'); return 1
    return run(a, m, D)


def run(a, m, D):
    t = open(D + '/net.v').read(); t = t[:t.index('`ifndef GLBL')] if '`ifndef GLBL' in t else t; open(D + '/net.v', 'w').write(t); os.chmod(D + '/uni', 0o755)
    for f in glob.glob(D + '/uni/*.v'):
        os.chmod(f, 0o644); x = open(f).read(); x = re.sub(r'(?s)\bspecify\b.*?\bendspecify\b', '', x).replace('glbl.GSR', "1'b0"); x = re.sub(r"\w+(?:\[\w+\])?\s*===\s*1'bz", "1'b0", x); x = re.sub(r"\w+(?:\[\w+\])?\s*!==\s*1'bz", "1'b1", x); open(f, 'w').write(x)          # (delays, timing checks, global reset, open pins: not here)
    for n, rst, v in (('FDRE', 'R', 0), ('FDSE', 'S', 1)): open(f'{D}/uni/{n}.v', 'w').write(FF % dict(n=n, r=rst, v=v))
    for n, rst, v in (('FDCE', 'CLR', 0), ('FDPE', 'PRE', 1)): open(f'{D}/uni/{n}.v', 'w').write(FFA % dict(n=n, r=rst, v=v))
    open(f'{D}/uni/CARRY8.v', 'w').write(CARRY)
    for k in range(1, 7): open(f'{D}/uni/LUT{k}.v', 'w').write(f'`timescale 1ps/1ps\nmodule LUT{k} #(parameter [{2 ** k - 1}:0] INIT = 0) (output O, ' + ', '.join(f'input I{i}' for i in range(k)) + f'); assign O = INIT[{{{", ".join(f"I{i}" for i in reversed(range(k)))}}}]; endmodule\n')
    open(f'{D}/uni/MUXF7.v', 'w').write('`timescale 1ps/1ps\nmodule MUXF7 (output O, input I0, input I1, input S); assign O = S ? I1 : I0; endmodule\n')
    open(f'{D}/uni/RAM32M16.v', 'w').write(RAM32); open(f'{D}/uni/RAM64M8.v', 'w').write(RAM64); open(f'{D}/uni/RAMB36E2.v', 'w').write(ramb()); open(f'{D}/uni/RAMB18E2.v', 'w').write('')
    shutil.copy(ROOT + '/sim/ut/DSP48E2.v', D + '/uni/')
    extra = []
    if a.module == 'voodoo_card':                                  # the modules of the netlist get names of their own: the source runs beside them
        names = re.findall(r'(?m)^module (\S+)', t); t = re.sub(r'(?m)^(module |  )(' + '|'.join(re.escape(n) for n in sorted(names, key=len, reverse=True)) + r')(?=\s)', lambda x: x[1] + ('\\net_' + x[2][1:] if x[2].startswith('\\') else 'net_' + x[2]), t); open(D + '/net_vd.v', 'w').write(t)
        extra = ['-DGATE', '-DSIMULATION', '-Wno-style', *[f'{a.tree}/{f}' for f in m['src']]]
    used = sorted(set(re.findall(r'^  (\w+) (?:#\(|\S+\s*$)', t, re.M)) & set(UNI)) + ['GND', 'VCC']; t1 = time.time(); shutil.rmtree(D + '/obj', ignore_errors=True); os.path.exists(D + '/tb') and os.remove(D + '/tb')
    r = subprocess.run(['verilator', '--cc', '--exe', '--build', '-j', '4', '-O3', '--x-assign', '0', '--x-initial', '0', '-CFLAGS', '-O2', '-Wno-fatal', '-Wno-lint', '--no-timing', '--timescale-override', '1ps/1ps', '--top-module', m['top'], '-Mdir', D + '/obj', '-o', D + '/tb',
                        D + ('/net_vd.v' if extra else '/net.v'), *extra, *[f'{D}/uni/{u}.v' for u in dict.fromkeys(used)], *[f'{ROOT}/{f}' for f in m['tb']]], capture_output=True, text=True, cwd=ROOT)
    if not os.path.exists(D + '/tb'): print((r.stdout + r.stderr)[-3000:]); print('!!! the netlist does not compile'); return 1
    print(f'  netlist simulator {time.time() - t1:.0f} s')
    if a.module == 'voodoo_card': return run_voodoo(a, D)
    with cf.ThreadPoolExecutor(4) as ex: R = list(ex.map(lambda s: subprocess.run([D + '/tb', a.commands, str(s)], capture_output=True, text=True), range(1, a.seeds + 1)))
    for s, r in enumerate(R, 1): print(f'  seed {s}:', (r.stdout + r.stderr).strip()[-400:])
    bad = any(r.returncode for r in R); print(f'{"!!!" if bad else "=== "} netlist of {a.module}: {"DIFFERENT from its model" if bad else "right"}'); return int(bad)


def run_voodoo(a, D):
    J = [('order',), ('mesh', '6'), ('evict', '12'), ('quad', '64', '48', '25', 'tzm'), ('quad', '16', '16', '60', 'tzb')] + [('random', str(s), '60') for s in range(1, a.seeds + 1)]; T = os.environ.get('VDTRACE')   # VDTRACE=<file.vdt>,<textures>,<frames>
    if T: J.append(('trace', *T.split(',')[:2], '-', '0', T.split(',')[2]))
    bad = 0; t0 = time.time()
    with cf.ThreadPoolExecutor(4) as ex:
        for j, r in zip(J, ex.map(lambda j: subprocess.run(['nice', '-n', '10', D + '/tb', *j], capture_output=True, text=True), J)):
            o = r.stdout + r.stderr; n = re.search(r'netlist: (\d+) clocks compared', o); ok = r.returncode == 0 and 'NETLIST' not in o and n; bad += not ok
            print(f'  {" ".join(os.path.basename(x) for x in j)}: ' + (f'{int(n[1]):,} clocks equal' if ok else '!!! ' + '\n      '.join(o.strip().split('\n')[-14:])), flush=True)
    print(f'{"!!!" if bad else "=== "} netlist of voodoo_card: {"DIFFERENT from the source" if bad else "right"} ({time.time() - t0:.0f} s)'); return int(bool(bad))


if __name__ == '__main__': sys.exit(main())
