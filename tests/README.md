# `ku5p-x86` 科学功能与性能双测试回归体系

本目录与 `sim/` 配套维护两套独立、可累计、可持续向完整 x86-32 / Windows 98 兼容扩展的验证与防退化门禁体系：

## 0. 快速回归（每次改完 SystemVerilog 先跑这个）

```
make regress            # 快速档：几分钟。lint、模块级随机对拍、全部定向测试、“历史失败程序”语料库、当天新种子的随机程序、性能探针
make regress-full       # 随机程序数量放大约 10 倍，长时间对拍；合并前或综合前跑
make regress-soc        # CPU 以外的整机：芯片组、磁盘、网络、VESA 模式、绘图引擎、显存端口
make regress-mutants    # 自检：把 mutants.json 里的每个已知缺陷逐个植回 RTL 副本，指定的测试必须报错
python3 sim/regress.py quick --only 'w3[0-9]|caches'     # 只跑名字匹配的；--list 列出全部；--seed N 重现某天的随机程序；--jobs N 并行数
```

失败时会打印单独重跑的命令，完整输出在 `sim/out/regress/<任务>.log`。需要带 `unicorn` 包的 Python、`verilator`、`nasm`。

| 组 | 内容 | 能抓什么 |
| :--- | :--- | :--- |
| module | `sim/ut/caches.cpp`：L1I＋L1D＋L2 按顶层方式连接，随机装载/存储/取指/DMA 对参考内存；`sim/ut/eq.py`：改动过的模块（整数 ALU、微指令译码器、x87 展开、余数修正）与最后一次验证过的版本逐拍对拍；`run_ut_suite.py` 的外设模块 | 丢存储、旧指令残留、死等；面积/时序改写时悄悄改变功能 |
| directed | `test_win98_std.py` W1～W48、`test_sys_m12.py`、`test_paging_m13.py`、`func_conformance.py`、`diff_unicorn.py` 等 | 每个修过的缺陷都有一个会在旧模型上失败的定向测试 |
| module | `sim/ut/caches.cpp`：L1I＋L1D＋L2 按顶层方式连接，随机装载/存储/取指/DMA 对参考内存；`sim/ut/trans.cpp`：超越函数和 FPREM 对自带的 320 位精确值（每个表项、靠近 π/2 倍数的自变量、四种舍入、成对的正弦余弦、任意时刻中止；表和微程序由 `tools/x87_trans_gen.py` 生成，`x87_trans_rom` 核对）；`sim/ut/eq.py`：改动过的模块（整数 ALU、微指令译码器、x87 展开、余数修正）与最后一次验证过的版本逐拍对拍；`run_ut_suite.py` 的外设模块 | 丢存储、旧指令残留、死等；面积/时序改写时悄悄改变功能 |
| directed | `test_win98_std.py` W1～W41、`test_sys_m12.py`、`test_paging_m13.py`、`func_conformance.py`、`diff_unicorn.py` 等 | 每个修过的缺陷都有一个会在旧模型上失败的定向测试 |
| corpus | `tests/corpus/*.asm`（同名 `.shell` 是外层的分页/中断代码） | 随机测试中真正失败过的程序，原样保存；时序窗口很窄，所以外壳也要一起存 |
| random | `fuzz_unicorn.py` 14 类 ×（平坦 / 分页＋中断 / 全程单步）、`fuzz_lfb.py` 显存读缓冲、`fuzz_tags.py` 标记字 | 新问题。种子每天变化：**同样的种子跑再多遍也不会发现新问题** |
| random／directed（指令集） | `fuzz_isa.py`：其他生成器从不产生的指令形式；`--mode pf`：ring 3 程序的页随时缺失或只读，任何指令都可能缺页重做；`test_isa_sys.py`：LOCK、门、段界限、特权、未定义操作码、缺页重做；`x87_exact.py`：用整数精确算术核对 x87（全部舍入/精度控制，超越指令打印最大误差）；`silicon386.py`：与真实 80386 的结果逐条比较（实模式、V86、16/32 位保护模式、段界限边界；完整的 941 个文件用环境变量 `SILICON386` 指定） | 参考模拟器自己的错误（Unicorn 2.1.4 在 LOOPE/LOOPNE 之后丢失 CF）；**已知未修的缺陷列在两个文件的 `OPEN` 表里，修好 RTL 后删掉对应项** |
| random | `fuzz_unicorn.py` 14 类 ×（平坦 / 分页＋中断 / 全程单步）、`fuzz_lfb.py` 显存读缓冲、`fuzz_tags.py` 标记字、`fuzz_rep_io.py` 端口串指令（REP INS/OUTS）对模型 | 新问题。种子每天变化：**同样的种子跑再多遍也不会发现新问题** |
| speed | `run_perf_suite.py` 探针，对比 `tests/baselines/r*.json` 最新一份，慢 2% 以上报错 | 不小心变慢 |

**新增缺陷的处理规则**（修完不算完，下面都做了才算）：
1. 写一个旧模型失败、新模型通过的测试：能在模块级重现就写进 `sim/ut/`，否则写定向测试；随机测试抓到的程序存进 `tests/corpus/`（首行 `; corpus {...}` 注明防的是什么、哪个提交修复）。
2. 在 `tests/mutants.json` 加一条：怎样用一处文字替换把缺陷植回去、哪个测试必须发现它；跑 `make regress-mutants --only 名字` 确认。
3. 记进 `docs/WIN98-NOTES.md`。
4. 功能有意改变后，把 `sim/ut/eq.py` 里的 `REF` 改成通过完整回归的提交；性能有意改变后存新的 `tests/baselines/r*.json`。

## 1. 功能一致性测试集（零容忍比特精确门禁 vs Unicorn 2.1.4）

统一入口：`python3 sim/run_func_suite.py --rebuild --mode <smoke|fast|full>`

| 层级 | 文件 | 覆盖范围 | 耗时 | 用途 |
| :--- | :--- | :--- | :---: | :--- |
| **Lint** | `verilator -Wall` | 17 个 SystemVerilog 模块静态零告警检查 | ~5s | 每次改动必过 |
| **F0 基础单测** | [unit_tests.py](../sim/unit_tests.py) | 部分寄存器、8/16/32 位乘除、非对齐转发、`REP` 串操作、x87 ext80 | ~1s | 每次改动必过 |
| **F1 专项边界集** | [func_conformance.py](../sim/func_conformance.py) | 27 项（**33 跑次**）微架构与 Win32/编译器险境：`INC/DEC` 保留 `CF` 及误预测回滚、`SHL CL=0` 标志保护、16 条件 `SETcc`/`CMOVcc` 矩阵、`BSF`/`BSR`/`BSWAP`/`BT*`/`SHLD`/`SHRD`/`XADD`/`CMPXCHG`、`FNSTCW/FLDCW/FISTP` 4 舍入模式与分支回滚、x87 8 层栈绕回/NaN 裁决/69 位 `FDIV/FSQRT`、延迟 Store 地址别名冲突（护航乱序访存消歧）、跨 32B 非对齐 SQ 转发、`REP MOVS/STOS`（含自修改代码 `rep_movsd_smc_selfcopy`）、跨 32B SMC、Win32 `RET imm16`/`LEAVE`/vtable 调用栈、Move/Zero 消除险境、Hammock 短分支、L1D/L2 脏行驱逐 | ~7s | 每次改动必过 |
| **F2 随机 Fuzz** | [fuzz_unicorn.py](../sim/fuzz_unicorn.py) | 9 大类确定性随机程序：`int_alu`, `mul_div`, `mem_sq_fwd`, `branch_rollback`, `rep_string`, `x87_stress`, `uc_smc`, `cache_thrash`, `win32_isa`（`--scale 0.5` 151 例 / 137,547 动态指令快速门禁，`--scale 1.5` **459 例 / 419,114 动态指令**全量签核） | ~100s / ~7m | 小步 `fast`，每波 `full` |

## 2. 科学性能测试与防退化集（JSON 基线快照 + 退化自动拦截）

统一入口：`python3 sim/run_perf_suite.py --mode <probes|fast|full> --ddr-lat 25 --fmax 192.20 --compare tests/baselines/v5.6.json --save tests/baselines/<ver>.json --fail-on-regress 2.0`

| 层级 | 文件 | 测量目标 | 耗时 |
| :--- | :--- | :--- | :---: |
| **P1 单因子微架构探针** | [perf_microbench.py](../sim/perf_microbench.py) | 14 项单变量隔离探针：ALU 依赖延迟、`u_alu_ilp` 峰值宽度、`u_inc_cf_loop`、`u_ld_use_l1`、`u_ld_bw`、`u_st_ld_fwd`、`u_fadd_lat`、`u_fmul_lat`、`u_fld_fmul_fadd` Horner、`u_fdiv_lat`、`u_fldcw_burst`、`u_br_misp_lat`、`u_rep_movsd_48b`、`u_rep_movsd_4k` | ~3s |
| **P2 快速宏观集** | [run_perf_suite.py](../sim/run_perf_suite.py) (`--mode fast`) | P1 + 12 项代表性编译载荷（`alu4`, `copy8`, `bits3`, `sort8111`, `idea4000`, `huff5000`, `ray96`, `nb_bitfield`, `nb_fourier`, `nb_lu`, `dhrystone`, `coremark_algo`） | ~2.5m |
| **P3 完整官方宏观集** | [run_perf_suite.py](../sim/run_perf_suite.py) (`--mode full`) | P1 + 全部 11 项原基准 + 全部 10 项官方 `nbench 2.2.3`（计算完整 **MEM / INT / FP 三大 Linux 指数**）+ **Dhrystone 2.1** + **CoreMark-Algo** | ~20m |
| **基线档案** | `tests/baselines/*.json` | 每个里程碑版本（`v4.9.json` → `v5.0.json` → ... → **`v5.6.json`**）的完整可机读性能快照 | — |

## 3. 面向后续 Windows 98 / 完整 x86-32 兼容的扩展路线

每次新增指令或特权/保护模式特性，必须同步向 `func_conformance.py` 与 `fuzz_unicorn.py` 增补对应定向与随机用例：
- **用户态 ISA（已随 `v5.x` 合入并进入 F1/F2 门禁）**：`BT/BTS/BTR/BTC` (`0F A3/AB/B3/BA/BB`)、`BSF/BSR` (`0F BC/BD`)、`SHLD/SHRD` (`0F A4/A5/AC/AD`)、`CMOVcc` (`0F 40..4F`)、`XADD`/`CMPXCHG`、`BSWAP`；待补：`RDTSC`、`CPUID`。
- **x87 完整兼容**：`FPREM`/`FPREM1`、`FSCALE`、`F2XM1`、`FYL2X`、`FPTAN`/`FPATAN`/`FSIN`/`FCOS`/`FSINCOS`、`FRNDINT`、`FCOMI`/`FUCOMI`、`FCMOVcc`、`FSAVE`/`FRSTOR`。
- **保护模式与 Win98 兼容（后续阶段）**：段描述符/GDT/LDT/IDT、32-bit 2 级分页 + TLB + Page Fault 精确异常、CPL 0/3 特权级切换与 TSS、硬件中断（8259A PIC / PIT / 键盘 / PCI / VGA）。
