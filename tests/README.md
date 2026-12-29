# 回归测试

测试程序在 `sim/`，本目录放它们的数据：`corpus/`（真正失败过的随机程序）、`mutants.json`（已知缺陷）、`baselines/`（性能基线）、`dos/`（在仿真的整机里运行的 DOS 小程序）、`voodoo_random.json`（3D 卡随机操作的标准答案）。

## 0. 快速回归（每次改完 SystemVerilog 先跑这个）

```
make regress            # 快速档：几分钟，216 项。lint、模块级随机对拍、全部定向测试、“历史失败程序”语料库、当天新种子的随机程序、性能探针
make regress-full       # 随机程序数量放大约 10 倍，长时间对拍；合并前或综合前跑
make regress-soc        # CPU 以外的整机：芯片组、磁盘、光驱、鼠标、TF 卡、VESA 模式、绘图引擎、显存端口
make regress-mutants    # 自检：把 mutants.json 里的每个已知缺陷逐个植回 RTL 副本，指定的测试必须报错
python3 sim/regress.py quick --only 'w3[0-9]|caches'     # 只跑名字匹配的；--list 列出全部；--seed N 重现某天的随机程序；--jobs N 并行数
```

缺参考文件或工具的任务打印 `SKIPPED:`，单独计数，不算通过。失败时会打印单独重跑的命令，完整输出在 `sim/out/regress/<任务>.log`。需要带 `unicorn` 包的 Python、`verilator`、`nasm`。

| 组 | 内容 | 能抓什么 |
| :--- | :--- | :--- |
| module（CPU，19 项） | `sim/ut/caches.cpp`：L1I＋L1D＋L2 按顶层方式连接，随机装载/存储/取指/DMA 对参考内存；`sim/ut/muldiv.cpp`：各种位数的除法；`sim/ut/trans.cpp`：超越函数和 FPREM 对自带的 320 位精确值（每个表项、靠近 π/2 倍数的自变量、四种舍入、成对的正弦余弦、任意时刻中止；表和微程序由 `tools/x87_trans_gen.py` 生成，`x87_trans_rom` 核对）；`checkers`：对照程序自己的豁免只放过已知的差异；`x87_exact.py`：用整数精确算术核对 x87（全部舍入/精度控制，超越指令打印最大误差）；`sim/ut/eq.py`：改动过的模块（整数 ALU、微指令译码器、x87 展开、余数修正）与最后一次验证过的版本逐拍对拍 | 丢存储、旧指令残留、死等；舍入错误；面积/时序改写时悄悄改变功能 |
| module（整机部件，29 项） | `run_ut_suite.py`（DDR4 桥、HDMI、IDE、光驱、时钟芯片、上位机程序；另有指令长度译码器和综合安全检查）；`win_post`、`s3_model`、`s3_cursor`、`vid_scaler`：S3 显卡和 HDMI 缩放；`link`、`card`、`card_tool`、`mkcard`：网络磁盘和 TF 卡（`card` 里的 `stall`：内存反复堵住时卡的时钟必须停下，不丢扇区）；`vhid`：虚拟键盘鼠标；`pins`、`script_names`：引脚寄存器的位置、跨时钟域指针的约束、发布脚本和其他脚本；`regress_runner`：回归框架自己（测试没有对电路下判断，就不能算查出缺陷）；`measure`、`probe_pmu`、`disk_tools`：板上的画面签名和计数快照（真实 RTL）、性能统计软件、磁盘映像的制作与检查；`mem_share`：内存读写换向要花时间时，3D 卡和处理器各分到多少（两边都有限值）；**`voodoo_random`**：3D 卡的随机操作（重叠三角形、填充、主机写像素、纹理、表），整个显存、像素计数器和主机读回的值必须与 `voodoo_random.json` 相同，并检查三角形后面紧跟的操作的先后顺序；**`voodoo_card`**：3D 卡的命令队列、到 DDR4 的通路（随机访问）、带自己内存的整卡（配置空间、写缓冲） | 顺序、丢失和重复、死等；撕裂的画面；网络或卡出错时丢扇区 |
| directed（94 项） | `test_win98_std.py` W1～W49、`test_sys_m12.py`、`test_paging_m13.py`、`test_nt5.py`（只有 Windows 2000/XP 才会做的事：大页、全局页、只读页里的 IDT、时钟校准）、`func_conformance.py`、`diff_unicorn.py` 等；`test_isa_sys.py`：LOCK、门、段界限、特权、未定义操作码、缺页重做；`silicon386.py`：与真实 80386 的结果逐条比较（实模式、V86、16/32 位保护模式、段界限边界；完整的 941 个文件用环境变量 `SILICON386` 指定；另外 16 个有内存操作数的文件见 `ref386.txt`） | 每个修过的缺陷都有一个会在旧模型上失败的定向测试；参考模拟器自己的错误（Unicorn 2.1.4 在 LOOPE/LOOPNE 之后丢失 CF） |
| corpus（16 项） | `tests/corpus/*.asm`（同名 `.shell` 是外层的分页/中断代码） | 随机测试中真正失败过的程序，原样保存；时序窗口很窄，所以外壳也要一起存 |
| random（56 项） | `fuzz_unicorn.py` 18 类 ×（平坦 / 分页＋中断 / 全程单步，其中 5 类的单步只在 full 档跑）、`fuzz_lfb.py` 显存读缓冲、`fuzz_tags.py` 标记字、`fuzz_rep_io.py` 端口串指令（REP INS/OUTS）对模型、`fuzz_isa.py` 其他生成器从不产生的指令形式（`--mode pf`：ring 3 程序的页随时缺失或只读，任何指令都可能缺页重做） | 新问题。种子每天变化：**同样的种子跑再多遍也不会发现新问题** |
| speed（2 项） | `run_perf_suite.py` 探针，对比 `tests/baselines/r*.json` 里编号最大的一份，慢 2% 以上报错；**`test_speed.py cpu`**：操作系统常做的事（页表遍历、干净页上的第一次写、缺页重做、中断、段寄存器、标志）和 10 个编译好的程序，对比 `tests/baselines/speed.json`，单项慢 1% 或整组平均慢 0.3% 报错，**任何一拍的变化都会打印**；`test_speed.py long` 只在 full 档跑 | 不小心变慢 |
| 其他性能门槛 | `voodoo_random` 里的 `test_speed.py voodoo`（清屏和 8 个场景的拍数，画面校验和必须相同）；`link` 里的 `time`（磁盘读写一个扇区的时间上限）；`vid-port`（各方最长等待、存储器空闲却有写在等、处理器读被插队的次数）；`soc` 档的 `vgawr`（写显存窗口的拍数） | 3D 卡、磁盘、内存仲裁、显存变慢 |

项数是快速档的，以 `--list` 为准。已知未修的缺陷列在 `x87_exact.py`、`test_isa_sys.py` 的 `OPEN` 表和 `silicon386.py` 的说明里，不算失败；修好 RTL 后删掉对应项。

植入缺陷的结果有三种：`found`（测试对电路下了判断，说它错；它通过时也会打印的行不算判断；没有缺陷时能跑完、植入后超时也算，日志里会写明）、`NOT FOUND`、`ERROR`（编译失败、缺文件、脚本损坏、测试自己崩溃：什么也没有证明）。后两种都让退出码不为 0。改了源码以后，植不进去的缺陷由快速档的 `regress_runner` 当场报出。`OPEN` 里的已知错误要写明确切的错误文字。

**新增缺陷的处理规则**（修完不算完，下面都做了才算）：
1. 写一个旧模型失败、新模型通过的测试：能在模块级重现就写进 `sim/ut/`，否则写定向测试；随机测试抓到的程序存进 `tests/corpus/`（首行 `; corpus {...}` 注明防的是什么、哪个提交修复）。
2. 在 `tests/mutants.json` 加一条：怎样用一处文字替换把缺陷植回去、哪个测试必须发现它；跑 `python3 sim/regress.py mutants --only 名字` 确认。
3. 记进 `docs/WIN98-NOTES.md`。
4. 功能有意改变后，把 `sim/ut/eq.py` 里的 `REF` 改成通过完整回归的提交；性能有意改变后存新的 `tests/baselines/r*.json`，并运行 `test_speed.py cpu --save`、`test_speed.py voodoo --save`，提交说明里写原因。
5. **性能修改也要有门槛**：为提速做的改动，在上面几处之一加一个数，并在 `mutants.json` 加一条“功能不变、只是变慢”的植入（如 `slow_jump_is_not_joined`），确认退回去会报错。

## 1. 原项目的测试（历史，v5.x）

下面是原项目 v5.x 留下的入口，仍可单独运行，但日常用上面的回归；当时的用例数、耗时和扩展计划已经过时，从略（见 git 历史）。

| 入口 | 内容 |
| :--- | :--- |
| `python3 sim/run_func_suite.py --rebuild --mode <smoke\|fast\|full>` | lint、[unit_tests.py](../sim/unit_tests.py)、[func_conformance.py](../sim/func_conformance.py)、[fuzz_unicorn.py](../sim/fuzz_unicorn.py) 的平坦模式 |
| `python3 sim/run_perf_suite.py --mode <probes\|fast\|full> --ddr-lat 25 --fmax <MHz> --compare tests/baselines/<旧>.json --save tests/baselines/<新>.json --fail-on-regress 2.0` | probes：[perf_microbench.py](../sim/perf_microbench.py) 的单项延迟和带宽；fast：再加十几个编译好的程序；full：再加全部旧基准、`nbench 2.2.3`、Dhrystone 2.1、CoreMark 算法 |
| `tests/baselines/v4.9.json`～`v5.6.json` | 原项目各版本的性能快照；现在的基线是 `r*.json` |
