"""mkrelease.py <tag> [current] ["<line about it>"...]: release/<tag>/ from the build .build/<tag>: bitstream (not in git), utilisation, timing summary, README with commit, clock, slack and SHA-256; 'current': release/current
points to it. Refuses a build whose timing is not met."""
import hashlib, os, re, shutil, sys
import labpath
W = labpath.W; tag = sys.argv[1]; A = sys.argv[2:]; cur = 'current' in A; text = [a for a in A if a != 'current']; B = f'{W}/.build/{tag}'; O = B + '/fpga/out_pc_soc'; R = f'{W}/release/{tag}'
rt = open(O + '/route_timing.rpt', errors='replace').read(); i = rt.index('Design Timing Summary')
sys.path.insert(0, W + '/sim'); from test_pins import bits, constraints, free, skew, timing
read = lambda f: open(f'{O}/{f}', errors='replace').read() if os.path.exists(f'{O}/{f}') else ''; x = next((p for p in (f'{B}/fpga/atk_ku5_pc.xdc', W + '/fpga/atk_ku5_pc.xdc') if os.path.exists(p)))          # (the constraints of the build, if they are there)
try: q = timing(rt); n = constraints(open(x).read()); sk = skew(read('bus_skew.rpt'), n); nb = bits(read('ptr_bits.rpt'), n); free(read('check_timing.rpt'))
except ValueError as e: sys.exit(f'timing not met: {e}')
wns, whs, wpws, tot = q['wns'], q['whs'], q['wpws'], q['total']
u = open(O + '/route_util.rpt').read(); use = lambda k: next((l.split('|')[2].strip() + ' (' + l.split('|')[-2].strip() + ' %)' for l in u.split('\n') if re.match(r'\|\s*' + re.escape(k), l)), '?')
rev = open(B + '/REV.txt').read().split('\n')[0]; log = ''.join(open(f'{B}/{f}', errors='replace').read()[:400000] for f in sorted(os.listdir(B)) if f.startswith('vivado_build')); m = re.search(r'SOC_CLK_DIV_F=([\d.]+), rate=(\d+)', log); mhz = int(m[2]) / 1e6 if m else 0
k = re.findall(r'>>> .*SoC clock 1500 MHz / ([\d.]+) = (\d+) Hz', ''.join(open(f'{B}/{f}', errors='replace').read() for f in sorted((f for f in os.listdir(B) if f.startswith('vivado_') and f.endswith('.log')), key=lambda f: os.path.getmtime(f'{B}/{f}')))); mhz = int(k[-1][1]) / 1e6 if k else mhz          # (chosen after routing, fpga/soc_clock.tcl)
os.makedirs(R, exist_ok=True); shutil.copy(O + '/ku5p_x86_pc_soc.bit', R); shutil.copy(O + '/route_util.rpt', R); open(R + '/timing_summary.txt', 'w').write(rt[max(0, rt.find('Timing Summary Report') - 200):i + 9000]); h = hashlib.sha256(open(R + '/ku5p_x86_pc_soc.bit', 'rb').read()).hexdigest()
open(R + '/README.md', 'w').write(f'''# {tag}：{mhz:.1f} MHz

- 代码：提交 `{rev}`（分支 `claude-perf`）；Vivado 2025.2，器件 xcku5p-ffvb676-2-i。
- 时序 `[时序报告]`：建立余量 {wns:+.3f} ns，保持余量 {whs:+.3f} ns，脉宽余量 {wpws:+.3f} ns，{tot} 个端点中失败 0 个；我们的 {n} 个跨时钟域指针共 {nb} 位，逐位核对都有约束，最小余量 {sk:.3f} ns。
- 资源：LUT {use('CLB LUTs')}，触发器 {use('CLB Registers')}，块 RAM {use('Block RAM Tile')}，URAM {use('URAM')}，DSP {use('DSPs')}。
- 位流 SHA-256：`{h}`（文件不在 git 里）。
''' + ''.join(f'- {t}\n' for t in text) + f'''- 性能与缺陷修复：[../../docs/RESULTS.md](../../docs/RESULTS.md)。

## 使用

```sh
./ku5 start --bit {tag}        # 只写 FPGA 的 SRAM，断电即失效；不动板上闪存
./ku5 stop
```

退回原版：下载 `ku5p-x86/fpga/out_pc_soc/ku5p_x86_pc_soc.bit`（v6.4，未改动）。磁盘镜像各版通用；4 MB 显存会让 Windows 的显示设置里多出 32 位色和更高分辨率，退回原版前先切回 800×600 16 位色。
''')
if cur:
    l = W + '/release/current'
    if os.path.lexists(l): os.remove(l)
    os.symlink(tag, l)
print(open(R + '/README.md').read())
