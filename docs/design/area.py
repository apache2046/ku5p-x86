"""area.py <tag>: the areas of the page (page.json: area) from .build/<tag>/fpga/out_pc_soc/route_hier.rpt. The SoC is the whole device without the three other parts; the last line of each part is what is left of its total"""
import json, os, sys
H = os.path.dirname(os.path.abspath(__file__)); tag = sys.argv[1]; rel = f'.build/{tag}/fpga/out_pc_soc/route_hier.rpt'; R = {}; stack = []
for l in open(f'{H}/../../{rel}'):
    c = l.split('|')
    if len(c) < 12 or not c[3].strip().isdigit(): continue
    d = (len(c[1]) - len(c[1].lstrip())) // 2; stack = stack[:d] + [c[1].strip()]; R['/'.join(stack[1:])] = [int(c[i]) for i in (3, 7, 8, 9, 10, 11)]          # LUT, FF, RAMB36, RAMB18, URAM, DSP
sub = lambda a, *b: [x - sum(y[i] for y in b) for i, x in enumerate(a)]
f = lambda v: f'{v:,}' if v else ''
cells = lambda v: [f(v[1]), f'{v[2]} / {v[3]}' if v[2] or v[3] else '', f(v[4]), f(v[5])]
P = 'u_pc_soc/'; C = P + 'u_cpu/'; V = 'u_voodoo/u_sst1/'; top = R['']; cpu, s3, vd = R[P + 'u_cpu'], R[P + 'u_s3_pci/u_s3'], R['u_voodoo']; soc = sub(top, cpu, s3, vd)
W = {'soc': (soc, [('DDR4 控制器', 'DDR4', R['u_ddr4_0']), ('磁盘库、网络、TF 卡', '磁盘库', R['u_link']), ('视频存储端口', '视频端口', R['u_vid_mem']), ('SB16 与 OPL3', '声音', R[P + 'u_sound']), ('缩放器与 HDMI', 'HDMI', R['u_hdmi_av']), ('DDR4 仲裁器', '仲裁', R['u_ddr4_bridge']),
         ('IDE 与 ATAPI', 'IDE', R[P + 'u_ide']), ('PCI 桥与 PIIX 功能', 'PCI', sub(R[P + 'u_s3_pci'], s3)), ('芯片组其余、虚拟键鼠、混音、胶合逻辑、遥测', '芯片组等', None)]),
     'cpu': (cpu, [('乱序后端', '后端', R[C + 'u_be']), ('取指与译码（含微指令缓存）', '取指译码', R[C + 'u_fe']), ('x87 与 MMX', 'x87', R[C + 'u_fpu']), ('装载/存储单元', '装载存储', R[C + 'u_lsu']), ('系统单元', '系统', R[C + 'u_sys']), ('L1D', 'L1D', R[C + 'u_l1d']), ('分支预测', '预测', R[C + 'u_bpu']),
         ('L2', 'L2', R[C + 'u_l2']), ('MMU', 'MMU', R[C + 'u_mmu']), ('乘除', '乘除', R[C + 'u_muldiv']), ('L1I', 'L1I', R[C + 'u_l1i']), ('其余', '其余', None)]),
     'g2d': (s3, [('S3 核（引擎、CRTC、流处理器）', 'S3 核', s3)]),
     'g3d': (vd, [('TMU：透视、LOD、纹理缓存、滤波', 'TMU', R[V + 'tmu']), ('FBI：行段、插值、像素流水、读缓存', 'FBI', R[V + 'fbi']), ('前端与命令 FIFO', '前端', R[V + 'frontend_core']), ('视频控制', '视频', R[V + 'video_control']), ('外壳、宿主队列、存储队列', '外壳', None)])}
A = {'source': rel + '；SoC 的数由整机减去另外三个部分得到', 'all': {'lut': top[0], 'ff': top[1], 'ram': f'{top[2]} / {top[3]}', 'uram': top[4], 'dsp': top[5]}}
for k, (t, L) in W.items():
    rest = sub(t, *[v for _, _, v in L if v is not None]); X = [[n, (v or rest)[0], s, cells(v or rest)] for n, s, v in L]; last = X.pop() if L[-1][2] is None else None; X.sort(key=lambda x: -x[1]); X += [last] if last else []
    A[k] = {'total': t[0], 'ff': f'{t[1]:,}', 'ram': f'{t[2]} / {t[3]}', 'uram': str(t[4]), 'dsp': str(t[5]), 'parts': X}; print(k, t, f'{100 * t[0] / 216960:.1f} %, {100 * t[0] / top[0]:.1f} % of the LUTs in use')
J = json.load(open(H + '/page.json')); J['area'] = A; open(H + '/page.json', 'w').write(json.dumps(J, ensure_ascii=False, indent=1) + '\n'); print('whole device', top, f'{100 * top[0] / 216960:.2f} %')
