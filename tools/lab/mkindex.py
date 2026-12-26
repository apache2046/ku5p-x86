"""mkindex.py: writes tools/lab/README.md: a line for every script, from its own first line"""
import ast, glob, os, re
D = os.path.dirname(os.path.realpath(__file__))
def first(f):
    s = open(f, errors='replace').read()
    if f.endswith('.py'):
        try: t = ast.get_docstring(ast.parse(s)) or ''
        except SyntaxError: t = ''
        t = t or next((l.lstrip('# ') for l in s.split('\n')[:4] if l.startswith('#') and not l.startswith('#!')), '')
    else: m = re.search(r'/\*(.*?)\*/', s, re.S); t = m[1] if m and m.start() < 40 else next((l.strip(';#/ ').removeprefix('REM ') for l in s.split('\n')[:6] if re.match(r'\s*(;|#(?!!|include)|//|REM )', l, re.I)), '')
    t = ' '.join(t.split()); return (t[:260] + ' …' if len(t) > 262 else t).replace('|', '\\|')
P = [('board', 'Board: start Windows, keyboard and mouse, pictures, games, benchmarks', 'linked into `.build/lab/board/`'), ('sim', 'Simulation, builds, analysis', 'linked into `.build/lab/t/`'), ('voodoo', 'The 3D card: recorded frames of games (gtrace_*: a Glide that writes down every command; vdtrace.py replays them in the RTL), the processor in the 3D games (c3_*), disks with the driver, measurements on the board', 'linked into `.build/lab/t/`'), ('vid', 'Pictures and video', 'linked into `.build/lab/vid/`'),
     ('guest', 'Programs for the PC itself (`build.py` compiles them into `.build/lab/guest/`)', ''), ('archive', 'Analysis scripts that the documents name, as they were when they were used', 'not kept up; paths and formats may have changed')]
o = ['# tools/lab：实验和板测用的脚本', '', '`python3 tools/lab/setup.py` 建好实验目录 `.build/lab`（在外置盘上；环境变量 `KU5_LAB` 可以换地方）：把这里的脚本链接进去，装好 Python 环境（numpy、pillow、unicorn）。', '',
     '脚本从自己的位置算出目录（`labpath.py`），不依赖临时目录；用 `.build/lab/venv/bin/python -B <脚本>` 运行。怎么用、得到过什么：`docs/WIN98-NOTES.md`。', '',
     '常用的几个：`board/qualify.py`（新位流的整套验收）、`board/fullboard.py`（其中的游戏和基准）、`board/start.py`（启动 Windows）、`sim/build.py` → `sim/trials.py … route` → `sim/mkrelease.py`（从源码到正式版位流）。', '',
     '这份清单由 `mkindex.py` 从各脚本的第一行说明生成。', '']
for d, t, n in P:
    B = {'APPS.BAT': 'all applications one after the other (apps2.py)', 'RUNN.BAT': 'nbench, Super PI, 7-Zip (rung.py)', 'RUNS.BAT': 'WinQuake and Quake II (rung.py)'}
    F = sorted(f for f in glob.glob(f'{D}/{d}/*') if os.path.isfile(f) and not f.endswith(('.pyc', '.new', '.patch'))); o += [f'## `{d}/`：{t}' + (f'（{n}）' if n else ''), '', '| File | What it does |', '|---|---|']
    for f in F:
        if os.path.basename(f) == 'labpath.py': continue
        x = B.get(os.path.basename(f)) or first(f); x = re.sub(r'^' + re.escape(os.path.basename(f)) + r'\s*[:—-]?\s*', '', x) if x.startswith(os.path.basename(f) + ':') else x; o.append(f'| `{os.path.basename(f)}` | {x} |')
    o.append('')
open(D + '/README.md', 'w').write('\n'.join(o)); print('README.md:', sum(l.startswith('| `') for l in o), 'scripts,', sum(l.endswith('|  |') for l in o), 'without a description')
