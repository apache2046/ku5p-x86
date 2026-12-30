"""home.py: the first part of docs/index.html (what the project is, pictures, figures, how to begin) and all of docs/en/index.html, from the same data. build.py calls home(language).
Numbers: PERF is the board acceptance of vd15 against v6.4 (docs/RESULTS.md, docs/WIN98-NOTES.md 3.10); everything else is also in the report and carries its label there."""
import html
import figures
E = html.escape
GH = 'https://github.com/apache2046/ku5p-x86'
SITE = 'https://apache2046.github.io/ku5p-x86/'
REL = dict(name='vd18', mhz='169.0', part='xcku5p-ffvb676-2-i')
# picture, size, (title zh, en), (text zh, en)
SHOTS = [
    ('winxp', (800, 600), ('Windows XP SP3', 'Windows XP SP3'), ('自带的 S3 与 IDE 驱动，800×600，16 位色', 'Its own S3 and IDE drivers, 800×600, 16-bit colour')),
    ('win98', (800, 600), ('Windows 98 SE', 'Windows 98 SE'), ('复位后 7–9 秒到桌面', 'Desktop 7–9 seconds after reset')),
    ('win2000', (800, 600), ('Windows 2000 SP4', 'Windows 2000 SP4'), ('自带的 S3 与 IDE 驱动', 'Its own S3 and IDE drivers')),
    ('linux', (800, 600), ('Linux 4.9', 'Linux 4.9'), ('Debian 9 用户态，13 秒到桌面', 'Debian 9 userland, desktop in 13 seconds')),
    ('starcraft', (640, 480), ('星际争霸：母巢之战', 'StarCraft: Brood War'), ('200 对 200 的大战地图，2D 引擎，640×480', '200 against 200 units, 2D engine, 640×480')),
    ('unreal', (640, 480), ('Unreal', 'Unreal'), ('Voodoo，时间演示 30.7 帧/秒', 'Voodoo, time demo at 30.7 fps')),
    ('ut', (640, 480), ('虚幻竞技场', 'Unreal Tournament'), ('Voodoo，固定录像 14.6 帧/秒', 'Voodoo, recorded demo at 14.6 fps')),
    ('halflife', (640, 480), ('半条命 Uplink', 'Half-Life: Uplink'), ('Voodoo，OpenGL，固定录像 50.8 帧/秒', 'Voodoo, OpenGL, recorded demo at 50.8 fps')),
    ('diablo2', (640, 480), ('暗黑破坏神 II', 'Diablo II'), ('Voodoo，Glide，25 帧/秒，游戏自身的上限', 'Voodoo, Glide, 25 fps, the limit of the game itself')),
    ('redalert', (640, 400), ('红色警戒', 'Red Alert'), ('大战地图 37.4 帧/秒，640×400', 'Large battle at 37.4 fps, 640×400')),
]
# (name zh, en), low, high, (remark zh, en)
PERF = [
    (('应用程序', 'Applications'), 2.12, 2.40, ('6 项与 7 项。含 MMX 与 32 位磁盘驱动的作用', '6 and 7 programs. Includes the effect of MMX and of 32-bit disk access')),
    (('半条命、Tribes、怪物卡车', 'Half-Life, Tribes, Monster Truck Madness'), 1.67, 1.67, ('软件渲染，3 项，在 s34i 上测得', 'Software rendering, 3 games, measured with s34i')),
    (('SPEC95 类程序', 'SPEC95-class programs'), 1.62, 1.62, ('12 项，开源替代程序', '12 open-source stand-ins')),
    (('DOS 游戏', 'DOS games'), 1.61, 1.61, ('13 项', '13 tests')),
    (('星际争霸大战回放', 'StarCraft battle replays'), 1.42, 1.49, ('2 段', '2 replays')),
    (('其中主时钟', 'Of which: clock'), 1.042, 1.042, ('160.0 → 166.7 MHz', '160.0 → 166.7 MHz')),
]
# Phil's DOS benchmark pack, frames a second, 320x200: 3DBench 1.0c, PC Player, Doom demo3 max, Quake demo1; ours on the board (tools/lab/board/dosbench.py), the others from their own pages on 28 December 2026 (docs/research/peers.md)
TESTS = ['3DBench 1.0c', 'PC Player', 'Doom demo3', 'Quake demo1']
PEERS = [
    (('本项目 vd15', 'This project, vd15'), None, ('三发射乱序，166.7 MHz', 'three-wide out of order, 166.7 MHz'), (370.9, 134.1, 197.1, 94.6)),
    ('z86_pc 0.2', 'https://github.com/nand2mario/z86_pc', ('三发射乱序，150 MHz（最坏情况 104.7）', 'three-wide out of order, 150 MHz (worst case 104.7)'), (154.7, 61.8, 90.0, 37.8)),
    ('ao486 TetriumDX', 'https://github.com/ZbuntowanyKamulec/ao486_TetriumDX_MiSTer', ('单发射顺序，75 MHz', 'scalar in order, 75 MHz'), (110.7, 22.6, 50.6, 16.5)),
    ('open486', 'https://github.com/open486/open486_fpga', ('8 级流水，100 MHz', '8-stage pipeline, 100 MHz'), (95.6, 22.8, 50.4, 17.0)),
]
FEAT = [
    (('最新的 Windows', 'Newest Windows'), ('XP SP3', 'XP SP3'), ('NT 4.0', 'NT 4.0'), ('98 SE', '98 SE'), ('98 SE；可选版本写着 XP', '98 SE; XP claimed for an optional build')),
    (('MMX', 'MMX'), ('有', 'yes'), ('无', 'no'), ('未写明', 'not stated'), ('未写明', 'not stated')),
    (('2D 引擎', '2D engine'), ('S3 Trio64V+', 'S3 Trio64V+'), ('未写明', 'not stated'), ('SVGA', 'SVGA'), ('自有', 'its own')),
    (('3D 加速', '3D accelerator'), ('Voodoo', 'Voodoo'), ('未写明', 'not stated'), ('无', 'none'), ('没有提到', 'not mentioned')),
]
FIGS = [
    ('169.0 MHz', ('主时钟，布线后建立、保持与脉宽全部满足', 'Main clock; set-up, hold and pulse width met after routing'), '时序'),
    (('3 µop/拍', '3 µops/clock'), ('乱序执行，重排序缓冲 64 项，带 80 位 x87 与 MMX', 'Out of order, 64-entry reorder buffer, 80-bit x87 and MMX'), 'RTL'),
    ('250–450 MHz', ('折合 Pentium II 的主频，随程序而异', 'Pentium II clock with the same speed, depending on the program'), '推导'),
    ('78.1 %', ('占用的 LUT，处理器、芯片组和两块显卡都在一片 FPGA 里', 'LUTs used: processor, chipset and both graphics cards in one FPGA'), '时序'),
    ('×2.2–2.5', ('四项 DOS 测试，对已公开的开源同类中的第二名', 'Four DOS benchmarks, against the next best published open-source project'), '推导'),
    ('5', ('种操作系统到桌面：Windows 98、2000、XP，Linux，ReactOS', 'operating systems reach the desktop: Windows 98, 2000, XP, Linux, ReactOS'), '板'),
]
LAB_EN = {'板': 'board', '仿': 'simulation', '时序': 'timing report', '推导': 'derived', 'RTL': 'RTL'}; LAB_ZH = {'板': '板上', '仿': '仿真', '时序': '时序报告', '推导': '推导', 'RTL': 'RTL'}; LAB_C = {'板': 'b', '仿': 's', '时序': 't', '推导': 'd', 'RTL': 'r'}
PARTS = [
    ('cpu', ('处理器核', 'Processor core'), ('从头写成的三发射乱序 i686。段寄存器重命名、按代码上下文区分的 4,096 行微指令缓存、128 项一级 TLB，针对 Windows 9x 的 16/32 位混合代码；一级缓存 64＋128 KB，二级 1 MB。',
        'Three-wide out-of-order i686, written from scratch. Segment renaming, a 4,096-line µop cache tagged by code context and a 128-entry L1 TLB are there for the mixed 16/32-bit code of Windows 9x. 64 + 128 KB L1, 1 MB L2.')),
    ('soc', ('SoC 平台', 'SoC platform'), ('i440FX/PIIX3 级 PC：DDR4 仲裁、IDE 磁盘与光驱、SB16 与 OPL3、HDMI 输出、千兆网。磁盘整张放进 DDR4，来自网络或 microSD 卡。',
        'An i440FX/PIIX3-class PC: DDR4 arbiter, IDE disk and CD-ROM, SB16 and OPL3, HDMI output, gigabit Ethernet. The disk is held in DDR4 and comes from the network or a microSD card.')),
    ('g2d', ('2D 适配器', '2D adapter'), ('与 S3 Trio64V+ 兼容，4 MB 显存，Windows 自带驱动直接可用。由 kr260-pc 的 S3 改进而来：绘图引擎按显存行成组处理像素，寄存器与窗口写改为投递。',
        'S3 Trio64V+ compatible with 4 MB; Windows uses its built-in driver. Developed from the S3 of kr260-pc: the drawing engine works on whole memory lines, register and window writes are posted.')),
    ('g3d', ('3D 加速器', '3D accelerator'), ('与 3dfx Voodoo Graphics 兼容，使用 3dfx 官方驱动。125 MHz，每拍一个像素，相邻三角形在流水线里重叠；由开源的 zSST 改进而来。',
        '3dfx Voodoo Graphics compatible, used with the original 3dfx driver. 125 MHz, one pixel a clock, neighbouring triangles overlap in the pipeline; developed from the open-source zSST.')),
]
STEPS = [
    (('克隆，建立 Python 环境，跑一遍回归。不需要板子，需要 Verilator。', 'Clone, set up Python and run the regression. No board needed; Verilator is.'), f'git clone {GH}.git\ncd ku5p-x86\npython3 tools/lab/setup.py\nmake regress'),
    (('下载发布版位流，放到 release/vd18。只能用于这块板子：别的板子引脚不同。也可以用 Vivado 2025.2 从源码生成，见 README。', 'Download the bitstream of the release into release/vd18. It is for this board only: other boards have other pins. Or build it from source with Vivado 2025.2, see the README.'), f'curl -L -o release/vd18/ku5p_x86_pc_soc.bit {GH}/releases/download/vd18/ku5p_x86_pc_soc.bit'),
    (('启动。电脑通过 JTAG 装入位流，经千兆网线提供磁盘、键盘和鼠标，画面从 HDMI 输出。', 'Start. The computer loads the bitstream over JTAG and serves disk, keyboard and mouse over the Ethernet cable; the picture is on HDMI.'), '# Windows 98, Windows XP, microSD\n./ku5 start\n./ku5 start --image xp\n./ku5 card'),
]
DOCS = [
    ('docs/RESULTS.md', ('成绩、缺陷、资源与已知限制', 'Results, defects, resources, known limits')), ('docs/research/cpu2000.md', ('与 1997–2001 年真实处理器的比较，附来源', 'Comparison with real processors of 1997–2001, with sources')),
    ('docs/research/peers.md', ('与同类开源项目的比较', 'Comparison with other open-source projects')), ('docs/WIN98-NOTES.md', ('工作笔记：每项优化与缺陷的来龙去脉', 'Working notes: the story of every optimisation and defect')), ('docs/research/win2000-xp.md', ('Windows 2000 与 XP 的适配', 'Windows 2000 and XP')),
    ('docs/research/linux.md', ('Linux', 'Linux')), ('docs/research/tf-disk.md', ('不接电脑，从 microSD 卡启动', 'Starting from a microSD card without a computer')), ('THIRD_PARTY.md', ('第三方部分与许可证', 'Third-party parts and licences')),
]
T = dict(
    zh=dict(sub='一台做在单片 FPGA 里的 PC。乱序执行的 x86 处理器、芯片组、2D 与 3D 显卡全部是逻辑电路，运行原版 Windows 98、2000、XP 和 Linux。', src='GitHub 源码', begin='上手', dl='下载位流', report='技术报告', rel='发布版 {name}，{mhz} MHz，{part}', date='2026 年 12 月 30 日',
            nav=[('#peers', '对比'), ('#speed', '性能'), ('#parts', '结构'), ('#begin', '上手'), ('#docs', '文档'), ('#top', '技术报告')], other='English', theme='切换深浅色', shot='画面取自板子的 HDMI 输出，逐像素采集。', pick='选择画面',
            peers='据我们所知，最快的开源 FPGA x86 PC', peersp='同一个 DOS 测试包，320×200，帧/秒。四项都是第二名的 2.2 到 2.5 倍；乱序处理器、2D 引擎和 Voodoo 在同一片 FPGA 里，芯片中没有 ARM 硬核帮忙。', peersn='其他项目的数字取自它们自己的说明，2026 年 12 月 28 日查阅，没有复测；器件和运行环境不同。z86 是最接近的同类，也早于本项目公开了乱序 x86 核。', peersm='条件、出处与别人做得更好的地方', proj='项目',
            speed='同样的工作，比起点版本快 1.4 到 2.4 倍', speedp='起点是 v6.4，同一块板子，160 MHz。时钟只贡献 4 %，其余来自每拍做的工作更多：浮点、访存、系统指令与显存写入。每组取几何平均，用发布版 vd15（166.7 MHz）在板上测得；vd18 的主时钟再快 1.4 %。', speedl='速度比，v6.4 为 1', more='逐项结果与口径', moreh='#sec-results',
            parts='四个部分，一片 FPGA', partsp='面积与布线后占用的 LUT 成比例。瓶颈是布线而不是逻辑：空闲的 22 % 大多用不上。', chapter='阅读这一篇', begin2='上手', beginp='板子是正点原子 ATK-KU5，还需要 JTAG 下载器、HDMI 显示器和一根网线。',
            beginn='仓库里没有操作系统、游戏和 3dfx 驱动；磁盘映像要用自己的安装介质制作。从源码构建目前只在作者的环境里完整跑过。', docs='文档', old='旧版 v6.4 的网页', oldt='改动之前的设计，留作对照', copy='复制', foot='为本项目写的源码以 MIT 许可证发布；整机含 GPL 3.0 的部分，整机与位流按 GPL 3.0 分发，见 THIRD_PARTY.md。游戏与操作系统的画面版权归各自的权利人。'),
    en=dict(sub='A PC inside a single FPGA. The out-of-order x86 processor, the chipset and both graphics cards are all logic; it runs unmodified Windows 98, 2000, XP and Linux.', src='Source on GitHub', begin='Get started', dl='Download', report='Technical report (Chinese)', rel='Release {name}, {mhz} MHz, {part}', date='30 December 2026',
            nav=[('#peers', 'Comparison'), ('#speed', 'Performance'), ('#parts', 'Architecture'), ('#begin', 'Get started'), ('#docs', 'Documents'), ('../#top', 'Report')], other='中文', theme='Light or dark', shot='Pictures are taken from the HDMI output of the board, pixel by pixel.', pick='Choose a picture',
            peers='To our knowledge the fastest open-source x86 PC on an FPGA', peersp='The same DOS benchmark pack, 320×200, frames a second: 2.2 to 2.5 times the next best in all four. The out-of-order processor, a 2D engine and a Voodoo share one FPGA, with no ARM core in the chip to help.', peersn='Figures of the other projects are from their own pages, read on 28 December 2026 and not measured again; devices and conditions differ. z86 is the closest relative, and its out-of-order x86 core was public before this one.', peersm='Conditions, sources and what others do better (Chinese)', proj='Project',
            speed='The same work, 1.4 to 2.4 times as fast as the starting point', speedp='The starting point is v6.4 on the same board at 160 MHz. The clock adds only 4 %; the rest is more work per clock in floating point, memory access, system instructions and writes to video memory. Geometric means, measured on the board with release vd15 (166.7 MHz); the clock of vd18 is another 1.4 % faster.', speedl='Speed ratio, v6.4 is 1', more='All results and how they were measured (Chinese)', moreh='../#sec-results',
            parts='Four parts, one FPGA', partsp='Areas are in proportion to the LUTs used after routing. The limit is wiring, not logic: most of the free 22 % cannot be used.', chapter='Read the chapter (Chinese)', begin2='Get started', beginp='The board is an ALIENTEK ATK-KU5. You also need a JTAG cable, an HDMI display and an Ethernet cable.',
            beginn='The repository has no operating systems, games or 3dfx driver; disk images are made from your own installation media. So far the build from source has only been run in the author’s environment.', docs='Documents', old='Web page of v6.4', oldt='The design before the changes, for comparison', copy='Copy', foot='Source written here is under the MIT licence; the PC contains parts under the GPL 3.0, so the whole and its bitstreams are under the GPL 3.0, see THIRD_PARTY.md. Pictures of games and operating systems belong to their owners.'))
CHIP_EN = {'CPU 处理器核': 'Processor core', '3D 加速器': '3D', 'SoC 平台': 'SoC platform', '2D 适配器': '2D adapter', '空闲': 'Free', '乱序后端': 'Out-of-order back end', '取指与译码（含微指令缓存）': 'Fetch and decode', 'x87 与 MMX': 'x87 and MMX', '装载/存储单元': 'Load/store unit', '系统单元': 'System', '分支预测': 'Branch', '乘除': 'Mul', '其余': 'Rest',
           'DDR4 控制器': 'DDR4 controller', '磁盘库': 'Disk', '芯片组等': 'Chipset', '声音': 'Sound', '仲裁': 'Arb.', 'S3 核': 'S3 core', 'S3 核（引擎、CRTC、流处理器）': 'S3 core', '前端': 'Front', '视频': 'Video', '外壳': 'Shell', '视频端口': 'Video', '后端': 'Back end', '取指译码': 'Fetch', '装载存储': 'LSU', '系统': 'System', '预测': 'Branch', '，占芯片': ', of the chip', '，': ', ', '：': ': ', '芯片 LUT 面积按四个部分划分': 'LUT area of the chip by part'}

def chip(lang):
    s = figures.fig_chip()
    if lang == 'zh': return s
    for a in sorted(CHIP_EN, key=len, reverse=True): s = s.replace(E(a), CHIP_EN[a])
    return s

def home(lang, svg=chip):
    t = T[lang]; i = 0 if lang == 'zh' else 1; up = '' if lang == 'zh' else '../'; L = lambda x: x if isinstance(x, str) else x[i]
    lab = lambda k: f'<b class="e {LAB_C[k]}">{(LAB_ZH if lang == "zh" else LAB_EN)[k]}</b>'
    first = SHOTS[0]; o = []
    o.append(f'<div class="site"><a class="brand" href="#">KU5P x86 PC</a><nav aria-label="{"页面" if lang == "zh" else "Page"}">' + ''.join(f'<a href="{h}">{E(n)}</a>' for h, n in t['nav']) + f'</nav><div class="tools"><a href="{"en/" if lang == "zh" else "../"}" hreflang="{"en" if lang == "zh" else "zh-CN"}">{t["other"]}</a><a href="{GH}">GitHub</a><button id="theme" type="button" aria-label="{t["theme"]}" title="{t["theme"]}"><svg viewBox="0 0 20 20" width="18" height="18" aria-hidden="true"><circle cx="10" cy="10" r="7.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M10 2.8a7.2 7.2 0 0 1 0 14.4z" fill="currentColor"/></svg></button></div></div>')
    o.append(f'<header class="hero"><div class="ht"><h1>KU5P x86 PC</h1><p class="st">{E(t["sub"])}</p><p class="go"><a class="bt1" href="{GH}">{t["src"]}</a><a class="bt2" href="{GH}/releases">{t["dl"]}</a><a class="bt2" href="#begin">{t["begin"]}</a><a class="bt2" href="{"#top" if lang == "zh" else "../#top"}">{t["report"]}</a></p><p class="by">{E(t["rel"].format(**REL))}<br>{t["date"]}</p></div>'
             f'<figure class="screen"><div class="scr"><img id="shot" src="{up}img/{first[0]}.webp" width="{first[1][0]}" height="{first[1][1]}" alt="{E(first[2][i])}" fetchpriority="high"></div><figcaption id="shotcap" aria-live="polite"><strong>{E(first[2][i])}</strong> {E(first[3][i])}</figcaption>'
             f'<div class="thumbs" role="group" aria-label="{t["pick"]}">' + ''.join(f'<a href="{up}img/{n}.webp" data-w="{w}" data-h="{h}" data-n="{E(a[i])}" data-d="{E(d[i])}" title="{E(a[i])}"{" aria-current=true" if n == first[0] else ""}><img src="{up}img/{n}_s.webp" width="{192 if h != 400 else 192}" height="{144 if h != 400 else 120}" alt="{E(a[i])}"></a>' for n, (w, h), a, d in SHOTS) + f'</div><p class="shn">{t["shot"]}</p></figure></header>')
    o.append('<section class="hs figs"><dl>' + ''.join(f'<div><dd>{E(L(a))}</dd><dt>{E(b[i])} {lab(k)}</dt></div>' for a, b, k in FIGS) + '</dl></section>')
    mx = [max(p[3][k] for p in PEERS) for k in range(4)]; nm = lambda p: f'<a href="{p[1]}">{E(L(p[0]))}</a>' if p[1] else E(L(p[0]))
    o.append(f'<section class="hs" id="peers"><div class="hh"><h2>{t["peers"]}</h2><p>{t["peersp"]}</p></div><div class="tw"><table class="peer"><thead><tr><th>{t["proj"]}</th>' + ''.join(f'<th>{x}</th>' for x in TESTS) + '</tr></thead><tbody>' + ''.join(f'<tr{" class=us" if not p[1] else ""}><th scope="row">{nm(p)}<small>{E(p[2][i])}</small></th>' + ''.join(f'<td><b>{v:.1f}</b><i style="width:{100 * v / mx[k]:.1f}%"></i></td>' for k, v in enumerate(p[3])) + '</tr>' for p in PEERS) + '</tbody></table></div>'
             f'<div class="tw"><table class="feat"><thead><tr><th></th>' + ''.join(f'<th>{E(L(p[0]))}</th>' for p in PEERS) + '</tr></thead><tbody>' + ''.join('<tr><th scope="row">' + E(f[0][i]) + '</th>' + ''.join(f'<td{" class=us" if k == 0 else ""}>{E(x[i])}</td>' for k, x in enumerate(f[1:])) + '</tr>' for f in FEAT) + f'</tbody></table></div><p class="nb">{t["peersn"]} <a href="{GH}/blob/main/docs/research/peers.md">{t["peersm"]}</a></p></section>')
    M = 2.4; rows = ''.join(f'<div class="pr{" ck" if lo < 1.1 else ""}"><span class="pn">{E(n[i])}<small>{E(r[i])}</small></span><span class="pb0" aria-hidden="true"><i style="width:{100 * lo / M:.1f}%"></i>' + (f'<i class="hi" style="width:{100 * (hi - lo) / M:.1f}%"></i>' if hi > lo else '') + f'</span><span class="pv">×{lo:.2f}' + (f'–{hi:.2f}' if hi > lo else '') + '</span></div>' for n, lo, hi, r in PERF)
    o.append(f'<section class="hs" id="speed"><div class="hh"><h2>{t["speed"]}</h2><p>{t["speedp"]}</p></div><div class="perf" style="--one:{100 / M:.2f}%"><p class="pl">{t["speedl"]} {lab("板")}</p>{rows}</div><p class="mo"><a href="{t["moreh"]}">{t["more"]}</a></p></section>')
    o.append(f'<section class="hs" id="parts"><div class="hh"><h2>{t["parts"]}</h2><p>{t["partsp"]}</p></div><div class="pt"><div class="cm">{svg(lang)}</div><div class="pl4">' + ''.join(f'<article style="--c:var(--{p})"><h3>{E(n[i])}</h3><p>{E(d[i])}</p><a href="{"" if lang == "zh" else "../"}#{p}">{t["chapter"]}</a></article>' for p, n, d in PARTS) + '</div></div></section>')
    o.append(f'<section class="hs" id="begin"><div class="hh"><h2>{t["begin2"]}</h2><p>{t["beginp"]}</p></div><ol class="steps">' + ''.join(f'<li><p>{E(a[i])}</p><pre class="sh">{E(c)}</pre></li>' for a, c in STEPS) + f'</ol><p class="nb">{t["beginn"]}</p></section>')
    o.append(f'<section class="hs" id="docs"><div class="hh"><h2>{t["docs"]}</h2></div><ul class="dl">' + (f'<li><a href="{up}#top">{t["report"]}</a></li>' if lang == 'en' else '') + ''.join(f'<li><a href="{GH}/blob/main/{f}">{E(a[i])}</a><small>{E(f)}</small></li>' for f, a in DOCS) + f'<li><a href="{up}v6.4/">{t["old"]}</a><small>{t["oldt"]}</small></li></ul></section>')
    return ''.join(o)
