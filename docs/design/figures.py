"""figures.py: the drawings and charts of docs/index.html. Every function returns HTML (inline SVG, or rows of <div> bars that wrap on a phone); colours are the CSS variables of template.html,
so light and dark need no second version. build.py calls fig_<name>() for a line "!fig name ..." in parts/*.md. J: facts.json, V: page.json"""
import html, itertools
E = html.escape; J = V = None
PART = dict(soc='SoC', cpu='CPU', g2d='2D', g3d='3D', ev='评估')

class Svg:
    ids = itertools.count(1)
    def __init__(s, w, h, label, least=900): s.w, s.h, s.label, s.least, s.o, s.id = w, h, label, least, [], f'a{next(Svg.ids)}'
    def zone(s, x, y, w, h, label='', c='soc', at='tl'):
        s.o.append(f'<rect class="zn" style="--c:var(--{c})" x="{x}" y="{y}" width="{w}" height="{h}" rx="4"/>')
        if label: s.o.append(f'<text class="zt" style="--c:var(--{c})" x="{x + 10 if at == "tl" else x + w - 10}" y="{y + 18}" text-anchor="{"start" if at == "tl" else "end"}">{E(label)}</text>')
    def box(s, x, y, w, h, title, subs=(), c='soc', tag='', kind='', left=False, ts=15, tp='tr'):
        subs = [subs] if isinstance(subs, str) else list(subs); n = len(subs); H = 19 + 16.5 * n; t = y + (h - H) / 2 + 14.5; a, X = ('start', x + 12) if left else ('middle', x + w / 2)
        s.o.append(f'<g style="--c:var(--{c})"><rect class="bx {kind}" x="{x}" y="{y}" width="{w}" height="{h}" rx="3"/><text class="bt" x="{X}" y="{t:.1f}" text-anchor="{a}" font-size="{ts}">{E(title)}</text>' +
                   ''.join(f'<text class="bs" x="{X}" y="{t + 18 + 16.5 * i:.1f}" text-anchor="{a}">{E(q)}</text>' for i, q in enumerate(subs)) + (f'<text class="tg" x="{x + w - 6 if tp[1] == "r" else x + 4}" y="{y - 5 if tp[0] == "t" else y + h + 14}" text-anchor="{"end" if tp[1] == "r" else "start"}">{E(tag)}</text>' if tag else '') + '</g>')
    def line(s, p, c=None, both=False, dash=False, head=True, w=1.6):
        k = f' style="stroke:var(--{c})"' if c else ''; d = 'M' + 'L'.join(f'{x} {y}' for x, y in p)
        s.o.append(f'<path class="ln{" da" if dash else ""}"{k} stroke-width="{w}" d="{d}"' + (f' marker-end="url(#{s.id})"' if head else '') + (f' marker-start="url(#{s.id})"' if both else '') + '/>')
    def text(s, x, y, t, a='middle', cls='lb', c=None): s.o.append(f'<text class="{cls}" x="{x}" y="{y}" text-anchor="{a}"' + (f' style="fill:var(--{c})"' if c else '') + f'>{E(t)}</text>')
    def cdc(s, x, y, h, down=False):                       # crossing between two clocks: a double bar
        s.o.append(''.join(f'<line class="cd" x1="{x + d}" x2="{x + d}" y1="{y - h / 2}" y2="{y + h / 2}"/>' if not down else f'<line class="cd" x1="{x - h / 2}" x2="{x + h / 2}" y1="{y + d}" y2="{y + d}"/>' for d in (-2.5, 2.5)))
    def raw(s, t): s.o.append(t)
    def out(s): return (f'<div class="fig" tabindex="0"><svg viewBox="0 0 {s.w} {s.h}" style="min-width:{s.least}px" role="img" aria-label="{E(s.label)}"><defs><marker id="{s.id}" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="9.5" markerHeight="9.5" markerUnits="userSpaceOnUse" orient="auto-start-reverse">'
                        f'<path d="M0 .6L7.4 4L0 7.4z" class="ah"/></marker></defs>{"".join(s.o)}</svg></div>')

# ------------------------------------------------------------------ the chip: areas by part
def squarify(items, x, y, w, h):
    T = sum(i[1] for i in items); k = w * h / T; out = []; items = list(items)
    while items:
        horiz = w < h; side = w if horiz else h; row, t, best = [], 0, 1e9
        while items:
            c = items[0]; t2 = t + c[1] * k; ln = t2 / side; r = max(max(q[1] * k / ln / ln, ln * ln / (q[1] * k)) for q in row + [c])
            if row and r > best: break
            row.append(items.pop(0)); t, best = t2, r
        ln = t / side; p = x if horiz else y
        for c in row:
            o = c[1] * k / ln; out.append((c, p if horiz else x, y if horiz else p, o if horiz else ln, ln if horiz else o)); p += o
        if horiz: y += ln; h -= ln
        else: x += ln; w -= ln
    return out
def areas():
    A = V['area']; tot = 216960; g = []
    for k in ('cpu', 'g3d', 'soc', 'g2d'): m = A[k]['parts']; g.append((k, A[k]['total'], sorted(m, key=lambda q: -q[1])))
    return tot, g
def fig_chip():
    tot, G = areas(); used = sum(g[1] for g in G); S = Svg(680, 560, '芯片 LUT 面积按四个部分划分', 0); names = dict(cpu='CPU 处理器核', g3d='3D 加速器', soc='SoC 平台', g2d='2D 适配器', free='空闲')
    top = squarify(sorted([(g[0], g[1]) for g in G] + [('free', tot - used)], key=lambda q: -q[1]), 0, 0, 680, 560); M = {g[0]: g for g in G}
    for (k, v), x, y, w, h in top:
        x, y, w, h = x + 1.5, y + 1.5, w - 3, h - 3; pc = f'{100 * v / tot:.1f} %'
        if k == 'free': S.raw(f'<g data-t="空闲：{v:,} LUT，{pc}"><rect class="fr" x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}"/><text class="bs" x="{x + 8:.1f}" y="{y + 19:.1f}">空闲 {pc}</text></g>'); continue
        S.raw(f'<g style="--c:var(--{k})"><rect class="th" x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}"/><text class="tt" x="{x + 8:.1f}" y="{y + 18:.1f}">{names[k] if w > 130 else PART[k]} {pc}</text>')
        for (n, a, *sh), X, Y, W, H in squarify(M[k][2], x + 1.5, y + 26, w - 3, h - 27.5):
            s = sh[0] if sh else n; em = lambda q: sum(1 if ord(c) > 255 else .56 for c in q); fit = next((q for q in (n, s) if em(q) * 13.5 + 10 < W), None)
            S.raw(f'<g data-t="{E(n)}：{a:,} LUT，占芯片 {100 * a / tot:.1f} %"><rect class="tc" x="{X + .8:.1f}" y="{Y + .8:.1f}" width="{max(0, W - 1.6):.1f}" height="{max(0, H - 1.6):.1f}"/>' + (f'<text class="tl" x="{X + 7:.1f}" y="{Y + 18:.1f}">{E(fit)}</text>' + (f'<text class="bs" x="{X + 7:.1f}" y="{Y + 35:.1f}">{a:,}</text>' if H > 44 and W > 52 else '') if fit and H > 22 else '') + '</g>')
        S.raw('</g>')
    return S.out()

# ------------------------------------------------------------------ part I
def fig_soc():
    S = Svg(1200, 806, 'SoC 框图：处理器核、设备互连、芯片组、磁盘库、S3、Voodoo、HDMI、DDR4 仲裁器和控制器')
    S.zone(12, 12, 1176, 704, '片内：xcku5p-ffvb676-2-i', 'line2', 'tr')
    S.box(40, 40, 430, 122, '处理器核 u_cpu', ['三发射乱序 i686，MMX，80 位 x87（第 II 篇）', 'L1I 64 KB · L1D 128 KB · L2 1 MB（UltraRAM）', '主设备：存储行、设备总线、投递写'], 'cpu', 'soc 169.0 MHz')
    S.box(256, 238, 796, 62, '设备互连与译码：u_pc_soc、PCI 桥', '地址译码 · CF8h/CFCh 配置空间 · ISA 字节时序机 · 系统 BIOS 64 KB 与显卡 BIOS 32 KB（块 RAM）', 'soc', 'soc')
    S.line([(300, 162), (300, 236)], both=True); S.text(308, 188, '设备总线 32 b', 'start'); S.text(308, 204, '请求/应答，1 笔在途', 'start')
    S.line([(450, 162), (450, 199), (706, 199), (706, 236)], 'g2d', w=2.2); S.line([(450, 199), (1110, 199), (1110, 358)], 'g3d', w=2.2); S.text(462, 190, '投递写：每拍一个 32 b＋4 BE，无应答', 'start'); S.text(716, 222, '→ S3', 'start', 'lb', 'g2d'); S.text(462, 218, '← S3 帧缓冲行读：4 × 64 b', 'start', 'lb', 'g2d'); S.text(1100, 222, '→ Voodoo（绕过 PCI 桥）', 'end', 'lb', 'g3d')
    S.line([(84, 162), (84, 586)], 'cpu', both=True, w=2.6); [S.text(96, 380 + 17 * i, t, 'start') for i, t in enumerate(('存储端口', '256 b（一行 32 字节）', '读 ≤ 4 笔在途', '写 4 笔投递'))]; S.cdc(84, 520, 22, True); S.text(96, 524, '异步 FIFO ×3', 'start')
    S.box(256, 360, 168, 196, '芯片组', ['8259×2 · 8254', '8237×2（通道 1、5）', '8042 · MC146818', 'SB16 · OPL3', '软驱桩 · COM1 只发', '虚拟键鼠 u_vhid', '混音 48 kHz'], 'soc', 'soc'); S.line([(340, 300), (340, 358)], both=True); S.text(348, 334, 'ISA 8 b', 'start')
    S.box(456, 360, 168, 62, 'IDE / ATAPI', 'PIO；1F0h，IRQ14', 'soc', 'soc'); S.line([(540, 300), (540, 358)], both=True); S.text(548, 334, '8/16/32 b', 'start')
    S.box(456, 462, 168, 94, '磁盘库与链路 u_link', ['RGMII → 千兆网 → 主机', 'SD 4 b → microSD（只读）', '写队列 16,384 扇区'], 'soc', 'ui · gmii', tp='br'); S.line([(540, 422), (540, 460)], both=True); S.cdc(540, 441, 22, True); S.text(556, 445, '扇区', 'start')
    S.box(656, 360, 168, 82, 'S3 Trio64V+', ['绘图引擎 64 b', '显存前 1 MB：UltraRAM'], 'g2d', 'soc'); S.line([(706, 300), (706, 358)], 'g2d', w=2.2); S.line([(770, 300), (770, 358)], both=True); S.text(778, 334, '32 b', 'start')
    S.box(656, 486, 168, 70, '视频存储端口', ['镜像写 · 显示行', '叠加层 · 画面库'], 'soc', 'soc · ui', tp='bl'); S.line([(706, 442), (706, 484)], 'g2d'); S.line([(770, 484), (770, 444)], 'g2d'); S.text(698, 468, '64 b', 'end'); S.text(738, 468, '128 b')
    S.box(862, 414, 128, 142, 'HDMI 输出', ['画面选择', '捕获 · 4 缓冲', '整数缩放', '1280×720p60', '48 kHz 音频'], 'soc', 'soc · pix 74.2'); S.line([(824, 400), (842, 400), (842, 436), (860, 436)], 'g2d'); S.text(843, 393, '光栅'); S.line([(824, 520), (860, 520)], both=True); S.text(843, 512, '256 b')
    S.box(1020, 360, 140, 132, 'Voodoo SST-1', ['命令 FIFO 16,384', 'FBI ＋ 1 个 TMU', '扫描输出 119 Hz'], 'g3d', 'vd 125', tp='bl'); S.line([(1040, 300), (1040, 358)], both=True); S.text(1034, 334, '32 b', 'end'); S.cdc(1040, 344, 18, True); S.line([(1020, 452), (992, 452)], 'g3d'); S.text(1006, 444, '光栅'); S.cdc(1110, 340, 22, True)
    S.line([(540, 556), (540, 586)], both=True); S.text(532, 576, '256 b', 'end'); S.line([(740, 556), (740, 586)], both=True); S.text(748, 576, '256 b，≤ 15 读在途', 'start'); S.line([(1110, 492), (1110, 586)], 'g3d', both=True); S.cdc(1110, 520, 22, True); S.text(1102, 556, '256 b', 'end'); S.text(1102, 572, '约 14 读在途', 'end')
    S.box(40, 588, 1120, 54, 'DDR4 仲裁器 u_ddr4_bridge：4 个客户 → 1 个端口，一次一条命令', '读至少 2 拍、写至少 3 拍 → 读 ≤ 4.0 GB/s，写 ≤ 2.67 GB/s（推导）；控制器里最多 28 笔读', 'soc', 'ui 250 MHz', tp='bl')
    S.line([(600, 642), (600, 662)], both=True, w=2.6); S.box(330, 664, 540, 42, 'DDR4 控制器（Xilinx ddr4 v2.2，原生端口 256 b × 250 MHz）', (), 'soc', '', '', ts=14); S.line([(600, 706), (600, 744)], both=True, w=2.6)
    S.box(330, 746, 540, 48, '2 × DDR4 x16，32 b，2000 MT/s，2 GB', '接口峰值 8.0 GB/s', 'line2', '', 'ext', ts=14); S.text(880, 775, '片外', 'start')
    S.text(500, 60, '图例', 'start', 'bt'); [S.box(500, 72 + 30 * i, 26, 18, '', (), c) or S.text(536, 86 + 30 * i, t, 'start') for i, (c, t) in enumerate((('soc', 'SoC 平台'), ('cpu', '处理器核'), ('g2d', '2D 适配器')))]; S.box(660, 72, 26, 18, '', (), 'g3d'); S.text(696, 86, '3D 加速器', 'start')
    S.cdc(673, 111, 18); S.text(696, 116, '跨时钟域的队列或握手', 'start'); S.line([(660, 140), (688, 140)], w=2.4); S.text(696, 145, '宽数据通路；方框旁的小字是时钟域', 'start')
    return S.out()
def flow(rows, h, label, least=900, W=1200, gap=26):
    S = Svg(W, h, label, least)
    for r in rows:
        x = r.get('x', 10); n = len(r['b']); w = r.get('w') or (r.get('W', W - 20) - gap * (n - 1)) / n
        for i, b in enumerate(r['b']):
            S.box(x, r['y'], w, r['h'], b[0], b[1], b[2] if len(b) > 2 else r['c'], b[3] if len(b) > 3 else '')
            if i < n - 1:
                k = b[4] if len(b) > 4 else '>'; m = r['y'] + r['h'] / 2
                if k != ' ': S.line([(x + w, m), (x + w + gap - 2, m)] if k != '<' else [(x + w + gap, m), (x + w + 2, m)], both=k == '=')
                if len(b) > 5: S.cdc(x + w + gap / 2 - 1, m, 20)
            x += w + gap
    return S
def fig_disk():
    S = flow([dict(y=30, h=92, c='soc', b=[('任务文件与扇区缓冲', ['PIO，512 字节 × 1', 'REP INS/OUTS 成块'], 'soc', 'soc', '=', 1), ('磁盘库 u_store', ['64 KB 一格，直接映射', '每扇区 1 位“在场”', '缺则请求，16 ms 重发'], 'soc', 'ui', '='), ('DDR4', ['扇区 256–2048 MB', '标记表 240–256 MB'], 'line2', '', ' '), ('来源：网络', ['UDP 8650，1 KB 一片', '主机映像只读'], 'soc', 'gmii', ' '), ('来源：microSD', ['CMD18 流，CRC16', '只读，1–16 张盘'], 'soc', 'ui')])], 196, '磁盘通路')
    S.line([(1072, 122), (1072, 142), (372, 142), (372, 124)]); S.line([(834, 122), (834, 142)], head=False); S.text(700, 137, '填充：按需＋后台预取')
    S.line([(300, 122), (300, 172), (800, 172), (800, 124)], dash=True); S.text(560, 188, '回写：写入先进 DDR4，编号进 16,384 项队列（8 MB），窗口 64 扇区，主机确认后出队；microSD 模式下不回写'); return S.out()
def fig_display(): return flow([dict(y=26, h=78, c='soc', b=[('光栅选择', ['S3 或 Voodoo', '点使能，24 b'], 'soc', 'soc'), ('捕获', ['8 像素一行', '丢点的帧作废'], 'soc', 'soc'), ('画面库', ['4 缓冲 × 4 MB', 'DDR4 144–160 MB'], 'line2', '', '>'), ('行预取', ['提前一行', '两行块 RAM'], 'soc', 'soc', '>', 1), ('整数缩放', ['3× / 2× / 1:1', '居中'], 'soc', 'pix 74.2'), ('HDMI 编码', ['720p60', '24 b＋48 kHz'], 'soc', 'pix · 5×')])], 114, '显示输出通路').out()

# ------------------------------------------------------------------ part II
def fig_core():
    S = Svg(1200, 878, '处理器核微结构框图'); c = 'cpu'
    S.text(14, 30, '前端', 'start', 'zt'); S.zone(10, 40, 1180, 212, '', c); S.zone(10, 268, 1180, 262, '', c); S.zone(10, 546, 1180, 322, '', c); 
    S.box(26, 54, 300, 84, '分支预测', ['TAGE 8K＋6×16K · 统计修正器', 'ITTAGE · 返回栈 64（链表）', 'REP 次数 256＋256'], c)
    S.box(380, 54, 270, 84, '微指令缓存', ['4 路 × 1,024 组，每行 ≤ 4 µop', '标签含 7 位代码上下文'], c); S.box(712, 54, 214, 84, 'L1I 64 KB', ['4 路，32 字节行', '每字节 3 位预译码'], c); S.box(960, 54, 214, 84, 'FTB · I-TLB', ['FTB 128 组 × 2', 'I-TLB 128 项'], c)
    S.line([(326, 96), (378, 96)]); S.text(352, 88, '下一行'); S.line([(960, 96), (928, 96)])
    S.box(712, 168, 462, 72, '译码路径 D1–D2a–D2b', ['取指队列 4×16 B → 指令缓冲 32 B → 长度译码', '译码器 0：任意指令；译码器 1：简单指令，≤ 2 µop'], c); S.line([(819, 138), (819, 166)]); S.text(827, 157, '≤ 16 字节/拍', 'start')
    S.box(380, 168, 270, 72, '微指令队列 16 项', '4 个分布式 RAM 存储体，进 4 出 3', c); S.line([(515, 138), (515, 166)], w=2.4); S.text(523, 157, '4 µop/拍', 'start'); S.line([(712, 214), (652, 214)]); S.text(682, 206, '≤ 4 µop'); S.line([(712, 184), (682, 184), (682, 110), (652, 110)], dash=True); S.text(690, 157, '建行', 'start')
    S.line([(515, 240), (515, 280)], w=2.4); S.text(523, 263, '3 µop/拍', 'start')
    S.text(14, 288, '乱序后端', 'start', 'zt'); S.box(26, 296, 300, 66, '物理寄存器', ['INT 64×32 · FP/MMX 64×80', '标志 64 组 · CF 64 · 段与控制字 30'], c); S.box(380, 282, 340, 80, '重命名与派遣，3 µop/拍', ['检查点 16 个：分支、CLD/STD', '消除 NOP、FXCH、MOVQ mm,mm'], c); S.box(800, 282, 374, 80, '重排序缓冲 64 项，退休 3 µop/拍', ['系统单元、页表遍历、异常：只在队头', '其余冲刷从提交映射恢复'], c)
    S.line([(720, 322), (798, 322)]); S.line([(380, 330), (328, 330)], both=True)
    Q = [('ALU0', '8 项'), ('ALU1', '8 项'), ('ALU2', '8 项'), ('装载 LD', '8 项'), ('存储 ST', '8 项'), ('FP0', '8 项＋等候室 16'), ('FP1', '8 项＋等候室 16')]; U = [('ALU · 全部分支', '1 拍'), ('ALU · 乘 · 除', '1 / 3 / 3＋n 拍'), ('ALU · 移位 · 段装载', '1 拍'), ('装载地址', '每拍 1 个'), ('存储地址＋数据', '每拍 1 个'), ('加减 · 比较 · MMX', '3 / 1 / 1 拍'), ('乘除 · 超越 · MMX', '3 / 11 / 微程序')]
    S.line([(550, 362), (550, 382), (92, 382)], head=False); S.line([(550, 382), (1108, 382)], head=False)
    for i, (q, u) in enumerate(zip(Q, U)):
        x = 26 + i * 165.4; m = x + 77; S.line([(m, 382), (m, 392)]); S.box(x, 394, 154, 48, q[0], q[1], c, ts=14); S.line([(m, 442), (m, 460)]); S.box(x, 462, 154, 54, u[0], u[1], c, ts=12.5)
    S.text(14, 566, '存储子系统', 'start', 'zt'); a = 26 + 3 * 165.4
    S.box(440, 580, 420, 76, '装载/存储单元', ['LQ 16 · SQ 16 × 64 b；按字节转发，任意大小与对齐', '装载可越过地址未知的存储；等待表 256 项'], c); S.line([(a + 77, 516), (a + 77, 578)]); S.line([(a + 77 + 165.4, 516), (a + 77 + 165.4, 578)]); S.line([(1095, 516), (1095, 618), (862, 618)], dash=True); S.text(1087, 610, 'FP 存储数据直接写进 SQ', 'end')
    S.box(26, 580, 340, 76, '地址转换', ['D-TLB 128 项（装载、存储各一份）', 'L2 TLB 8,192 项 · 页表遍历器 1 个（队头）'], c); S.line([(440, 618), (368, 618)], both=True)
    S.box(440, 700, 420, 82, 'L1D 128 KB，4 路，4 体，写回', ['1 个缺失在途，缺失下仍可命中其他组', '存储合并缓冲 3 行 · 牺牲行 1 行 · 2 个预取流'], c); S.line([(600, 656), (600, 698)], both=True); S.text(608, 682, '每拍 1 次读＋1 次写（≤ 64 b）', 'start'); S.line([(196, 656), (196, 740), (438, 740)], both=True); S.text(300, 732, '遍历经过 L1D')
    S.box(930, 700, 244, 82, 'L2 1 MB，4 路，UltraRAM', ['每拍 1 次查找，4 项填充队列', '4 个预取流'], c); S.line([(860, 740), (928, 740)], both=True, w=2.4); S.text(894, 732, '256 b'); S.line([(1130, 700), (1130, 688), (1182, 688), (1182, 47), (819, 47), (819, 53)], dash=True); S.text(1176, 564, 'L1I 填充', 'end')
    S.line([(1052, 782), (1052, 826)], both=True, w=2.4); S.box(930, 828, 244, 30, 'SoC 存储端口 256 b', (), 'soc', ts=13); S.box(440, 828, 420, 30, 'SoC 设备总线 32 b · 投递写旁路 · 帧缓冲行读 4 × 64 b', (), 'soc', ts=13); S.line([(470, 656), (470, 692), (424, 692), (424, 843), (438, 843)], both=True)
    return S.out()
def fig_pipe():
    S = Svg(1200, 330, '流水线时序：微指令缓存路径与译码路径，以及分支猜错后的重定向'); X = lambda i: 178 + i * 92; c = 'cpu'
    for i in range(11): S.text(X(i) + 44, 20, 't' if not i else f't+{i}', cls='bs'); S.raw(f'<line class="gd" x1="{X(i)}" x2="{X(i)}" y1="28" y2="318"/>')
    def row(y, name, sub, st, i0=0, hot=()):
        S.text(8, y + 18, name, 'start', 'bt'); S.text(8, y + 35, sub, 'start', 'bs')
        for k, q in enumerate(st): S.raw(f'<g style="--c:var(--{c})"><rect class="bx{" hi" if k in hot else ""}" x="{X(i0 + k) + 2}" y="{y}" width="88" height="40" rx="2"/><text class="bt" font-size="13.5" x="{X(i0 + k) + 46}" y="{y + 25}" text-anchor="middle">{q}</text></g>')
    U = ['F1', 'F2', '重命名', '选择', '执行', '写回', '退休 1', '退休 2']; row(38, '译码路径', '多 3 拍', ['F1', 'F2', 'D1', 'D2a', 'D2b'] + U[2:]); row(96, '微指令缓存', '命中', U, 0, (4,)); row(184, '正确路径', '微指令缓存命中', U[:5], 6); row(242, '正确路径', '经译码器', ['F1', 'F2', 'D1', 'D2a', 'D2b'], 6)
    S.raw(f'<path class="ln" style="stroke:var(--g3d)" stroke-width="2" d="M{X(5) + 46} 136L{X(5) + 46} 204L{X(6)} 204" marker-end="url(#{S.id})"/>'); S.text(X(5) + 38, 174, '重定向', 'end', 'lb', 'g3d')
    S.raw(f'<line x1="{X(1)}" x2="{X(6) - 2}" y1="236" y2="236" class="ln" style="stroke:var(--g3d)" stroke-width="2"/>'); S.text((X(1) + X(6)) / 2, 254, '分支之后损失 5 个取指拍（推导）', cls='lb', c='g3d'); S.text((X(1) + X(6)) / 2, 298, '经译码器约 8 个（推导）', cls='lb', c='g3d'); return S.out()

# ------------------------------------------------------------------ part III
def fig_s3():
    c = 'g2d'; S = Svg(1200, 352, 'S3 核的写通路、引擎、显存与显示通路')
    R = [(10, '处理器存储队列', ['每拍 1 个 32 b 写'], 'cpu', 'soc'), (212, '写合并', ['1 行 8 字节', '7 拍空闲或换行即送'], c, ''), (414, '投递 FIFO', ['32 × 93 b', '用到 24 项停收'], c, ''), (616, '引擎命令 FIFO', ['16 × 53 b'], c, ''), (818, '绘图引擎', ['每步 ≤ 8 字节', '16 种混合，裁剪'], c, ''), (1020, '显存端口仲裁', ['写 2 拍，读 4 拍', '处理器优先'], c, '')]
    for i, (x, t, s, k, g) in enumerate(R): S.box(x, 24, 170, 78, t, s, k, g); i < 5 and S.line([(x + 170, 63), (x + 200, 63)])
    S.line([(499, 102), (499, 126), (1050, 126), (1050, 104)]); S.text(760, 121, 'A0000h 窗口与线性帧缓冲的写不经过引擎')
    S.box(818, 160, 170, 62, 'UltraRAM', ['前 1 MB，64 b'], c); S.box(1020, 160, 170, 62, '视频存储端口', ['合成 32 字节行'], 'soc', 'soc · ui', tp='br'); S.line([(1105, 102), (1105, 158)]); S.text(1112, 146, '镜像写', 'start'); S.line([(1070, 102), (1070, 144), (903, 144), (903, 158)], both=True)
    S.box(1020, 268, 170, 62, 'DDR4 128–132 MB', ['全部 4 MB 显存'], 'line2'); S.line([(1105, 222), (1105, 266)], both=True)
    T = [(818, '显示行缓冲', ['2 体，512 × 128 b']), (616, '流处理器', ['主流 · 叠加层 · 色键']), (414, '光标与调色板', ['64×64 硬件光标']), (212, '光栅', ['点使能，≤ 1 点/拍'])]
    S.line([(1020, 300), (990, 300)]); S.line([(818, 191), (95, 191), (95, 104)]); S.text(456, 184, '帧缓冲行读：4 × 64 b，进入核内 4 × 32 字节的读缓冲；1 MB 以上取自视频端口')
    for i, (x, t, s) in enumerate(T): S.box(x, 268, 170, 62, t, s, c); S.line([(x, 300), (x - 30, 300)])
    S.box(10, 268, 170, 62, 'HDMI 输出', ['见 §I.6'], 'soc'); return S.out()
def fig_voodoo():
    c = 'g3d'; S = Svg(1200, 620, 'Voodoo 流水线：队列、三角形设置、行段搜索、像素流水、纹理单元、存储接口')
    S.zone(196, 12, 994, 474, 'clk_vd 125 MHz', c, 'tr')
    S.box(10, 46, 160, 70, '处理器存储队列', ['每拍 1 个 32 b 写'], 'cpu', 'soc 169.0'); S.line([(170, 81), (212, 81)]); S.cdc(186, 81, 24)
    A = [(214, 168, '宿主队列', ['32 × 59 b', '用到 22 项停收']), (408, 176, '命令 FIFO', ['16,384 × 58 b', '26 块 RAMB36']), (610, 160, '浮点转定点', ['截断，组合逻辑']), (796, 176, '命令发出', ['状态不变的三角形', '前后重叠'])]
    for i, (x, w, t, s) in enumerate(A): S.box(x, 46, w, 70, t, s, c); i < 3 and S.line([(x + w, 81), (A[i + 1][0] - 2, 81)])
    S.line([(972, 81), (1080, 81), (1080, 148)])
    B = [(996, 178, '边函数设置', ['6 次 18×17 乘', '3 拍']), (790, 178, '行段搜索', ['每拍 8 个位置', '空段一次跳 32']), (584, 178, '发射', ['每拍 1 像素', '在途 ≤ 64']), (378, 178, '参数插值', ['9 个量，每像素重算', '18 次乘法'])]
    for i, (x, w, t, s) in enumerate(B): S.box(x, 150, w, 70, t, s, c); i < 3 and S.line([(x, 185), (B[i + 1][0] + B[i + 1][1] + 2, 185)])
    S.text(214, 176, '每像素三路并行：', 'start'); S.text(214, 194, '纹理、颜色与深度、参数', 'start'); 
    T = [(214, 190, 'TMU 前端', ['透视除法、LOD', '13 拍']), (430, 176, '纹素地址', ['每拍 4 个', '重排队列 64']), (632, 190, '纹理缓存 32 KB', ['2 路 × 256 组 × 64 字节', '组号异或，8 个填充']), (848, 176, '双线性滤波', ['权重 9 位', '每拍 1 个样本'])]
    S.line([(424, 220), (424, 242), (309, 242), (309, 254)])
    for i, (x, w, t, s) in enumerate(T): S.box(x, 256, w, 70, t, s, c); i < 3 and S.line([(x + w, 291), (T[i + 1][0] - 2, 291)])
    S.box(214, 378, 230, 84, '颜色、深度读缓存', ['各 8 KB，直接映射，32 字节行', '跟随写入更新', '用不到旧颜色时不读'], c); S.line([(396, 220), (396, 231), (204, 231), (204, 420), (212, 420)])
    S.box(484, 378, 300, 84, '像素流水 F0–F5，6 拍，II = 1', ['颜色合成 · 雾 · Alpha 测试', '深度测试 · 混合 · 抖动到 5:6:5'], c); S.line([(444, 420), (482, 420)]); S.line([(936, 326), (936, 352), (640, 352), (640, 376)])
    S.box(824, 378, 176, 84, '写合并', ['每平面 1 填 1 排', '16 字节行', '快速清除 16 字节/拍'], c); S.line([(784, 420), (822, 420)])
    S.box(1040, 378, 134, 84, '扫描输出', ['50 MHz 点', '119.05 Hz'], c); S.line([(1107, 378), (1107, 348)]); S.text(1107, 342, '→ HDMI 输出')
    S.box(214, 516, 960, 40, '存储队列：一条，按次序；扫描输出优先，FBI 与 TMU 轮转；在途约 14 行', (), c, ts=14); [S.line([(x, y), (x, 514)], both=b) for x, y, b in ((329, 462, True), (912, 462, False), (1107, 462, True))]; S.line([(727, 326), (727, 364), (804, 364), (804, 514)], both=True)
    [S.cdc(x, 500, 24, True) for x in (329, 804, 912, 1107)]; S.line([(690, 556), (690, 584)], both=True, w=2.4); S.box(484, 586, 412, 30, 'DDR4 仲裁器（ui 250 MHz）→ 帧缓冲 4 MB、纹理 4 MB', (), 'soc', ts=13); S.text(214, 504, 'ui 250 MHz', 'start'); return S.out()

# ------------------------------------------------------------------ charts made of <div>: rows (name, remark, [(value, colour, tip)], text at the end)
def bars(rows, top=None, unit='', wide='', cls=''):
    top = top or max(sum(q[0] for q in r[2]) for r in rows); o = []
    for n, d, seg, t in rows: o.append(f'<div class="br"><div class="bn">{n}' + (f'<small>{d}</small>' if d else '') + '</div><div class="bw"><div class="bb">' + ''.join(f'<i data-t="{E(tip)}" style="width:{100 * v / top:.2f}%;background:{c}"></i>' for v, c, tip in seg if v > 0) + f'</div></div><div class="bv">{t}</div></div>')
    return f'<div class="bars {cls}">{"".join(o)}</div>'
def pair(rows, colour, unit='', a='v6.4', b='s34i', low=False):
    top = max(max(r[2], r[3]) for r in rows); o = [f'<div class="lg"><span><i style="background:var(--old)"></i>{a}</span><span><i style="background:{colour}"></i>{b}</span></div><div class="bars two">']
    for n, d, x, y, t in rows: o.append(f'<div class="br"><div class="bn">{n}' + (f'<small>{d}</small>' if d else '') + f'</div><div class="bw"><div class="bb"><i data-t="{a}：{x}{unit}" style="width:{100 * x / top:.2f}%;background:var(--old)"></i></div><div class="bb"><i data-t="{b}：{y}{unit}" style="width:{100 * y / top:.2f}%;background:{colour}"></i></div></div><div class="bv">{t}</div></div>')
    return ''.join(o) + '</div>'
def fig_ceil():
    R = [('DDR4 接口峰值', '32 b × 2000 MT/s', 8000, '推导', 'var(--old)'), ('仲裁器上限，读', '每条 2 个 ui 拍', 4000, '推导', 'var(--old)'), ('仲裁器上限，写', '每条 3 个 ui 拍', 2667, '推导', 'var(--old)'), ('最坏的显示负载', '1024×768×32：扫描＋捕获＋输出', 555, '推导', 'var(--soc)'), ('处理器读，2 MB 数据块', '双字循环', 484, '板上', 'var(--soc)'), ('处理器复制，2 MB 数据块', 'x[m]=y[m]，双精度', 402, '板上', 'var(--soc)'), ('Voodoo 扫描输出', '640×480×16，119 Hz', 73, '推导', 'var(--soc)'), ('磁盘填充', '千兆网，峰值', 43, '板上', 'var(--soc)')]
    return bars([(n, d, [(v, c, f'{n}：{v:,} MB/s（{k}）')], f'{v:,} <small>{k}</small>') for n, d, v, k, c in R])
GAMES = [('Tribes', .97, 1.43, (11.5, 6.6, 2.12, 1.47, .15), (7.2, 5.4, .47, .17, .05)), ('英雄无敌 III', .66, 1.19, (23.2, 3.5, .85, 13.2, 5.5), (6.3, 2.6, .11, .35, 3.0)), ('主题医院', .47, 1.00, (8.2, .4, .33, 4.49, 1.59), (1.8, .3, .02, .32, .48)),
         ('Outpost 2', .39, .67, (33.9, 1.0, 2.21, 4.60, 23.1), (17.9, .3, .04, .17, 15.7)), ('Need for Speed', 1.05, 1.27, (3.7, 2.9, .05, .37, .30), (2.1, 1.7, .03, .07, .11)), ('怪物卡车', .79, 1.06, (4.4, 2.4, .12, 1.02, .38), (2.1, 1.3, .11, .18, .18))]
def fig_ipc(): return pair([(n, '', a, b, f'{a:.2f} → <b>{b:.2f}</b>') for n, a, b, _, _ in GAMES], 'var(--cpu)')
def fig_flush():
    K = [('条件分支', 'var(--s1)'), ('返回', 'var(--s2)'), ('地址转换', 'var(--s3)'), ('系统指令', 'var(--s4)'), ('其他', 'var(--old)')]; top = 33.9; o = ['<div class="lg">' + ''.join(f'<span><i style="background:{c}"></i>{n}</span>' for n, c in K) + '</div><div class="bars two">']
    def seg(n, r, v): q = list(v[1:]) + [max(0, round(v[0] - sum(v[1:]), 2))]; return '<div class="bb">' + ''.join(f'<i data-t="{n}，{r}，{k}：{x:.2f} 次/千条" style="width:{100 * x / top:.2f}%;background:{c}"></i>' for (k, c), x in zip(K, q) if x > 0) + '</div>'
    for n, _, _, a, b in GAMES: o.append(f'<div class="br"><div class="bn">{n}</div><div class="bw">{seg(n, "v6.4", a)}{seg(n, "s34i", b)}</div><div class="bv">{a[0]} → <b>{b[0]}</b></div></div>')
    rows = ''.join(f'<tr><td>{n}</td><td>{r}</td>' + ''.join(f'<td class="r">{x:.2f}</td>' for x in list(v[1:]) + [max(0, round(v[0] - sum(v[1:]), 2)), v[0]]) + '</tr>' for n, _, _, a, b in GAMES for r, v in (('v6.4', a), ('s34i', b)))
    return ''.join(o) + '</div><details class="dt"><summary>数据表</summary><div class="tw"><table><thead><tr><th>程序</th><th>版本</th>' + ''.join(f'<th class="r">{k}</th>' for k, _ in K) + f'<th class="r">合计</th></tr></thead><tbody>{rows}</tbody></table></div></details>'
def fig_steps():
    R = [('vd3b：首次上板', '走完整个外框', 64.54, 1), ('行段搜索，快速清除', '每拍 8 个位置；清除 16 字节/拍', 40.95, 1), ('32 KB 纹理缓存', '哈希组号；省去用不到的颜色读', 18.89, 1), ('去掉纹理预取（vd9、vd13）', '', 18.76, 1), ('时钟 125 MHz', '', 15.91, 1), ('三角形前后重叠（vd14、vd15）', '像素只等同一 8×1 小块里更早的三角形', 14.01, 1)]
    return bars([(n, d, [(v, 'var(--g3d)' if k else 'var(--old)', f'{n}：{v} ms/帧')], f'{v:.2f} ms') for n, d, v, k in R])
def fig_split():
    R = [('半条命 Uplink，vd13', '46.6 帧/秒', 16.7, 4.8, 21.5), ('半条命 Uplink，vd15', '50.6 帧/秒', 13.1, 6.7, 19.8), ('虚幻竞技场，vd3b', '10.1 帧/秒', 62, 37, 99.1), ('虚幻竞技场，vd6', '14.2 帧/秒', 57, 13, 70.1)]
    return '<div class="lg"><span><i style="background:var(--cpu)"></i>与像素数无关的部分</span><span><i style="background:var(--g3d)"></i>与像素数成正比的部分</span></div>' + bars([(n, d, [(a, 'var(--cpu)', f'{n}，固定部分：{a} ms'), (b, 'var(--g3d)', f'{n}，与像素成正比：{b} ms')], f'{a} ＋ {b} ms') for n, d, a, b, _ in R])
def fig_engine():
    R = [('8×8 图案填充', 7069, 654.5), ('SRCINVERT', 9601, 1602), ('PATINVERT', 10753, 1846), ('复制 320×320', 3681, 962), ('LineTo，约 500 点', 34.2, 12.6), ('TextOut，54 字符', 218, 84.2), ('矩形 16×16', 17.3, 6.6), ('实心填充 512×384', 701.6, 617.1)]
    return bars([(n, '', [(a / b, 'var(--g2d)', f'{n}：{a:,} → {b:,} µs')], f'×{a / b:.1f} <small>{a:,} → {b:,} µs</small>') for n, a, b in R], cls='lv')
def fig_route():
    P = [(186701, 'vd3', 1, '收敛'), (187122, 'vd6', 1, '收敛'), (188676, 'vd9', 1, '收敛'), (189351, 'vd10、vd11', 0, '三种布局都未收敛'), (191270, 'vd8', 0, '未收敛')]; S = Svg(1100, 150, '布线是否收敛与 LUT 数', 880); X = lambda v: 40 + (v - 186000) / 6000 * 1020
    S.raw(f'<rect class="ok" x="{X(186000)}" y="46" width="{X(188676) - X(186000):.1f}" height="44"/><line class="gd" x1="{X(186000)}" x2="{X(192000)}" y1="90" y2="90" style="stroke:var(--mut)"/>')
    for v in range(186000, 192001, 1000): S.raw(f'<line class="gd" x1="{X(v):.1f}" x2="{X(v):.1f}" y1="86" y2="94" style="stroke:var(--mut)"/>'); S.text(X(v), 112, f'{v:,}', cls='bs')
    for i, (v, n, ok, t) in enumerate(P):
        x = X(v); S.raw(f'<g data-t="{n}：opt_design 之后 {v:,} LUT（{v / 2169.6:.1f} %），{t}">' + (f'<circle cx="{x:.1f}" cy="68" r="7" style="fill:var(--soc);stroke:var(--bg)" stroke-width="2"/>' if ok else f'<path d="M{x - 6:.1f} 62l12 12m0-12l-12 12" style="stroke:var(--g3d)" stroke-width="3" fill="none"/>') + '</g>'); S.text(x, 38, f'{n}', cls='lb')
    S.text(550, 138, 'opt_design 之后的 LUT 数；圆点＝布线收敛，叉＝没有收敛', cls='bs'); return S.out()
def fig_groups(): return bars([(E(n), E(r), [(1 + v / 100, 'var(--cpu)', f'{n}：×{1 + v / 100:.2f}')], f'×{1 + v / 100:.2f}') for n, v, r in V['groups']])
def fig_progress():
    o = []
    for s in J['benchmarks']['progress']['series']:
        P = s['points']
        if not any(p['release'] == 'v6.4' for p in P): continue
        lo = s['lower_is_better']; y0 = P[0]['value']; v = [y0 / p['value'] if lo else p['value'] / y0 for p in P]; m = max(v) * 1.06; n = len(v); X = lambda i: 22 + i * 236 / (n - 1); Y = lambda q: 116 - (q - .9) / (m - .9) * 92; u = '秒' if s['unit'] == 's' else s['unit']
        g = f'<line class="gd" x1="22" x2="290" y1="{Y(1):.1f}" y2="{Y(1):.1f}"/><path fill="none" style="stroke:var(--cpu)" stroke-width="2" d="M' + 'L'.join(f'{X(i):.1f} {Y(q):.1f}' for i, q in enumerate(v)) + '"/>' + ''.join(f'<g data-t="{E(P[i]["release"])}：{P[i]["value"]:g} {u}（×{q:.2f}）"><circle cx="{X(i):.1f}" cy="{Y(q):.1f}" r="11" fill="transparent"/><circle cx="{X(i):.1f}" cy="{Y(q):.1f}" r="4.5" style="fill:var(--cpu);stroke:var(--bg)" stroke-width="2"/></g>' + (f'<text class="bs" x="{X(i):.1f}" y="140" text-anchor="{"start" if not i else "middle"}">{E(P[i]["release"])}</text>' if i in (0, n - 1) or n < 6 or i % 2 == 0 else '') for i, q in enumerate(v)) + f'<text class="bt" font-size="14" x="{X(n - 1) + 9:.1f}" y="{Y(v[-1]) + 5:.1f}">×{v[-1]:.2f}</text>'
        o.append(f'<div><h4>{E(s["name"])}</h4><svg viewBox="0 0 310 148" role="img" aria-label="{E(s["name"])}">{g}</svg></div>')
    return '<div class="mul">' + ''.join(o) + '</div>'
def fig_shots(): return '<div class="shots">' + ''.join(f'<figure><img src="{s["src"]}" alt="{E(s["alt"])}" loading="lazy"><figcaption>{E(s["alt"])}</figcaption></figure>' for s in V['shots']) + '</div>'
