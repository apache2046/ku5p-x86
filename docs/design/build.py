#!/usr/bin/env python3
"""build.py: makes docs/index.html (home and technical report, Chinese) and docs/en/index.html (home, English). They use docs/style.css, docs/page.js (both written by hand) and docs/img (pictures.py).
  home.py        the home: pictures, figures, how to begin, in both languages
  parts/*.md     the text, in the order of their names, in the small markup below
  facts.json     numbers with unit, label, source (results, changes, defects, list of programs)
  page.json      what exists only for this page: areas by part, groups, captions, commands
  figures.py     drawings and charts          template.html  the shell of both pages
Markup: "#part id|number|title|colour|remark" starts a part, "#lead ..." its abstract, "#keys a=b|..." its figures; "## title {id}" and "### title" are numbered here;
"!table id|caption" followed by rows "| a | b |" (the first is the head; a head cell ending in ">" is aligned right), "!fig name id|caption", "!src text" (origin of the table or
figure above), "!note text", "!data name" (tables made from the JSON files). In the text: **bold**, `code`, [板] [仿] [时序] [推导] [RTL] [估计] [通识] as labels, {{tab:id}} {{fig:id}} {{sec:id}} as references.
A `file` or `file:line` that is in the repository, and a commit that is in its history, become links to GitHub."""
import glob, hashlib, html, json, os, re, subprocess, sys
H = os.path.dirname(os.path.abspath(__file__)) + '/'; sys.path.insert(0, H); sys.dont_write_bytecode = True
import figures, home
E = html.escape; J, V = json.load(open(H + 'facts.json')), json.load(open(H + 'page.json')); figures.J, figures.V = J, V
LAB = {'板': ('b', '板上'), '仿': ('s', '仿真'), '时序': ('t', '时序报告'), '推导': ('d', '推导'), 'RTL': ('r', 'RTL'), '估计': ('d', '估计'), '通识': ('d', '通识'), '仓库': ('r', '仓库'), '状态': ('r', '状态')}
refs, used = {}, []
git = lambda *a: subprocess.run(['git', '-C', H, *a], capture_output=True, text=True).stdout.split('\n')
FILES = {l for l in git('ls-files', '--full-name', H + '../..') if l}; DIRS = {'/'.join(f.split('/')[:i]) for f in FILES for i in range(1, f.count('/') + 1)}; NAMES = {}; COMMITS = [l for l in git('rev-list', 'HEAD') if l]
for f in FILES: NAMES.setdefault(f.split('/')[-1], []).append(f)
def link(t):
    """the address on GitHub of `t`, or None"""
    m = re.match(r'([\w./-]+?)/?(?::(\d+)(?:[-–](\d+))?)?$', t)
    if not m: return None
    f = m[1]; f = f if f in FILES or f in DIRS else NAMES[f][0] if len(NAMES.get(f, ())) == 1 and '.' in f else None
    return f and f'{home.GH}/{"blob" if f in FILES else "tree"}/main/{f}' + (f'#L{m[2]}' + (f'-L{m[3]}' if m[3] else '') if m[2] else '')
code = lambda t: f'<code><a href="{link(t)}">{E(t)}</a></code>' if link(t) else f'<code>{E(t)}</code>'
commit = lambda c: f'<a href="{home.GH}/commit/{c}">{E(c)}</a>' if len(c) >= 7 and any(x.startswith(c) for x in COMMITS) else E(c)
def lab(t): return ''.join(f'<b class="e {LAB[k][0]}">{LAB[k][1]}</b>' for k in re.findall(r'\[(板|仿|时序|推导|RTL|估计|通识|仓库|状态)\]', t))
def inl(t):
    keep = []
    def hold(m): keep.append(code(m[1])); return f'\0{len(keep) - 1}\0'
    t = E(re.sub(r'`([^`]+)`', hold, t), quote=False); t = re.sub(r'\*\*(.+?)\*\*', r'<strong>\1</strong>', t); t = re.sub(r'\s?\[(板|仿|时序|推导|RTL|估计|通识|仓库|状态)\]', lambda m: f'<b class="e {LAB[m[1]][0]}">{LAB[m[1]][1]}</b>', t)
    def ref(m): used.append(m[1]); return f'<a class="x" href="#{m[1][5:] if m[1][:5] == "part:" else m[1].replace(":", "-")}">{refs[m[1]]}</a>' if m[1] in refs else m[0]
    t = re.sub(r'\{\{([a-z]+:[\w-]+)\}\}', ref, t); return re.sub('\0(\\d+)\0', lambda m: keep[int(m[1])], t)
wide = lambda c: sum(1 if ord(q) > 255 else .56 for q in re.sub(r'[*`]', '', c)) + 1
def table(head, rows, cls=''):
    R = [h.endswith('>') for h in head]; W = sum(max(wide(c) for c in col) for col in zip(head, *rows)); cls += (' nar' if any(R) and W < 38 else '') + (' few' if len(head) == 2 or W < (40 if len(head) == 3 else 26) else ''); head = [h.rstrip('>').strip() for h in head]
    return f'<div class="tw"><table class="{cls}"><thead><tr>' + ''.join(f'<th{" class=r" if r else ""}>{inl(h)}</th>' for h, r in zip(head, R)) + '</tr></thead><tbody>' + ''.join('<tr>' + ''.join(f'<td{" class=r" if r else ""} data-l="{E(re.sub(r"[*`]", "", h))}">{inl(c)}</td>' for c, h, r in zip(row, head, R)) + '</tr>' for row in rows) + '</tbody></table></div>'

# ------------------------------------------------------------------ parts made from the data files
val = lambda x: x['value'] if isinstance(x, dict) and 'value' in x else x
def num(x):
    if isinstance(x, list): return ' / '.join(num(i) for i in x)
    if isinstance(x, float): return f'{x:,.4g}' if abs(x) < 1000 else f'{x:,.0f}'
    return f'{x:,}' if isinstance(x, int) and not isinstance(x, bool) else str(x)
PN = figures.PART; chip = lambda p: f'<b class="p" style="--c:var(--{p})">{PN[p]}</b>'
def pick(name, L, now): return f'<div class="pick" data-f="{name}">' + ''.join(f'<button type="button" data-v="{E(v)}" aria-pressed="{"true" if v == now else "false"}">{E(v)}</button>' for v in L) + '</div>'
def d_results():
    rows, G = [], []
    for sec in ('main', 'new_games', 'disk', 'reference'):
        for r in J['benchmarks'][sec]:
            if r['status'] in ('doubtful', 'not_comparable'): continue
            a, b = val(r.get('v64')), val(r.get('s34i'))
            if b is None: continue
            g = V['group_names'].get(r['group'], r['group']); g in G or G.append(g); low = r['lower_is_better']; u = r['s34i'].get('unit') or ''; u = {'s': '秒', 'fps': '帧/秒'}.get(u, u); tm = r['status'] == 'timer_limited'; bad = r['status'] == 'v64_wrong'; q = None if a is None or tm or bad else (a / b if low else b / a)
            name = re.sub(r'(, fps|, s$|, MIPS|（秒）|（fps）|(?<=[秒级])（fps，3 次平均）|（不同画面/秒）)', '', r['name']); note = '帧率由游戏自己的定时器限制' if tm else r.get('note') or ''
            rows.append(f'<tr data-g="{E(g)}"><td>{E(name)}' + (f'<small>{E(note)}</small>' if note else '') + f'</td><td class="r" data-l="v6.4">{"—" if a is None else num(round(a, 2))}</td><td class="r" data-l="s34i">{num(round(b, 2))}</td><td data-l="单位">{E(u)}</td><td class="r" data-l="速度比">{"不计" if bad and a is not None else "—" if q is None else f"×{q:.2f}"}</td></tr>')
    return pick('res', G, G[0]) + '<div class="tw"><table class="fl" id="res"><thead><tr><th>项目</th><th class="r">v6.4</th><th class="r">s34i</th><th>单位</th><th class="r">速度比</th></tr></thead><tbody>' + ''.join(rows) + '</tbody></table></div>'
def d_changes():
    L = [(V['part_of'][c['id']], c) for c in J['optimisations']] + [(c['part'], c) for c in V['changes']]; o = []; order = ['soc', 'cpu', 'g2d', 'g3d', 'ev']
    for p, c in sorted(L, key=lambda q: order.index(q[0])):
        e = []
        for x in c['effects']:
            old, u, ch = x.get('old'), x.get('unit') or '', x.get('change'); u = '' if u == '文字' else u
            e.append(f'<li>{E(x["metric"])}：{(num(old) + " → ") if old is not None else ""}{num(x["value"])}{(" " + E(u)) if u and u[0] != "%" else E(u)}{f"（{E(ch)}）" if ch else ""} {lab(x["label"])}</li>')
        k = V['best'].get(c.get('id'), c.get('key', '')); kl = V['best_label'].get(c.get('id'), c.get('key_label', '[仿]'))
        o.append(f'<details class="chg" data-g="{PN[p]}"><summary>{chip(p)}<span>{E(c["title"])}</span><em>{E(k)} {lab(kl)}</em></summary><div><p><strong>原状</strong>　{E(c["slow"])}</p><p><strong>改动</strong>　{E(c["done"])}</p>' + (f'<p class="sm">{E(c["note"])}</p>' if c.get('note') else '') + f'<ul>{"".join(e)}</ul><p class="sm">首次上板：{E(str(c["first_on_board"]))}；提交 {"、".join(commit(x) for x in c["commits"])}</p></div></details>')
    return pick('chg', ['全部', 'SoC', 'CPU', '2D', '3D', '评估'], '全部') + f'<div id="chg">{"".join(o)}</div>'
def d_bugs():
    X = {b['id']: b for b in J['bugs']['instructive']}; X.update({b['id']: b for b in V['bugs']}); o = []
    for p, ids in V['bug_order']:
        o.append(f'<h4>{chip(p)} {V["part_names"][p]}</h4><div class="bugs">')
        for i in ids: b = X[i]; o.append(f'<article style="--c:var(--{p})"><h5>{E(b["title"])}</h5><dl><dt>现象</dt><dd>{E(b["symptom"])}</dd><dt>根因</dt><dd>{E(b["cause"])}</dd><dt>发现</dt><dd>{E(b["how_found"])}</dd><dt>修复</dt><dd>{E(b["fix"])}　<span class="sm">（{E("原有缺陷" if b["origin"] == "原版" else b["origin"])}；{E(b["affected"])}）</span></dd></dl></article>')
        o.append('</div>')
    return ''.join(o)
def d_buglist(): return '<details class="dt"><summary>原版 v6.4 的缺陷清单（25 项）</summary>' + table(['#>', '缺陷', '后果'], [[str(b['number']), b['defect'], b['effect']] for b in J['bugs']['original_list']]) + '</details>'
def d_games():
    L = [(g['n'], g['k'], g['m'], g['s'], g['r']) for g in V['games3d']] + [(g['name'], g['kind'], g['mode'], g['state'], g['remark']) for g in J['games_list']]; K = list(dict.fromkeys(q[1] for q in L))
    return pick('gam', K, K[0]) + '<div class="tw"><table class="fl" id="gam"><thead><tr><th>名称</th><th>画面</th><th>状态</th><th>说明</th></tr></thead><tbody>' + ''.join(f'<tr data-g="{E(k)}"><td><strong>{E(n)}</strong></td><td data-l="画面">{E(m)}</td><td data-l="状态">{E(s)}</td><td data-l="说明">{E(r or "")}</td></tr>' for n, k, m, s, r in L) + '</tbody></table></div>'
def d_area():
    o = []; tot = 216960
    for p in ('soc', 'cpu', 'g2d', 'g3d'):
        A = V['area'][p]; o += [f'<tr class="gr" style="--c:var(--{p})"><td>{chip(p)} {V["part_names"][p]}</td><td class="r">{A["total"]:,}</td><td class="r">{100 * A["total"] / tot:.1f} %</td><td class="r">{A["ff"]}</td><td class="r">{A["ram"]}</td><td class="r">{A["uram"]}</td><td class="r">{A["dsp"]}</td></tr>'] + [f'<tr><td class="in">{E(q[0])}</td><td class="r">{q[1]:,}</td><td class="r">{100 * q[1] / tot:.1f} %</td>' + ''.join(f'<td class="r">{x}</td>' for x in (q[3] if len(q) > 3 else [''] * 4)) + '</tr>' for q in A['parts']]
    o.append('<tr class="gr" style="--c:var(--mut)"><td>整个器件</td><td class="r">{lut:,}</td><td class="r">{p:.1f} %</td><td class="r">{ff:,}</td><td class="r">{ram}</td><td class="r">{uram}</td><td class="r">{dsp}</td></tr>'.format(p=100 * V['area']['all']['lut'] / tot, **V['area']['all']))
    return '<div class="tw"><table class="ar"><thead><tr><th>模块</th><th class="r">LUT</th><th class="r">占器件</th><th class="r">FF</th><th class="r">RAMB36 / 18</th><th class="r">URAM</th><th class="r">DSP</th></tr></thead><tbody>' + ''.join(o) + '</tbody></table></div>'
def d_releases():
    R = [[r['release'], r['what'], val(r['clock']), val(r['LUT']), val(r['BRAM']), val(r['DSP']), val(r['timing']['WNS'])] for r in J['resources_timing']['releases']] + V['releases']
    return table(['版本', '主要改动', '时钟 MHz>', 'LUT>', '占用>', '块 RAM>', 'DSP>', 'WNS ns>'], [[f'**{r[0]}**', r[1], f'{r[2]:.1f}', f'{r[3]:,}', f'{r[3] / 2169.6:.1f} %', num(r[4]), num(r[5]), '—' if r[6] is None else f'{r[6]:+.3f}'] for r in R])
def d_cmds(): return ''.join(f'<p class="ct">{E(t)}</p><pre class="sh">{E(c)}</pre>' for t, c in V['cmds'])
def d_tree(): return table(['目录', '内容'], [[f'`{a}`', b] for a, b in V['tree']])

# ------------------------------------------------------------------ the text
src = [l for f in sorted(glob.glob(H + 'parts/*.md')) for l in open(f).read().split('\n') + ['']]
def walk(emit):
    P = None; sec = sub = 0; n = {}; i = 0; o = []; toc = []; opened = False
    def cap(kind, word, rest, tail=''):
        k, _, c = rest.partition('|'); k = k.strip(); n[kind] = n.get(kind, 0) + 1; r = f'{word} {P["k"]}-{n[kind]}'; refs[f'{kind}:{k}'] = r; return f'<p class="cap" id="{kind}-{k}"><b>{r}</b>　{inl(c.strip())}{tail}</p>'
    while i < len(src):
        l = src[i].rstrip(); i += 1
        if not l: continue
        if l.startswith('#part '):
            if opened: o.append('</div></section>')
            a = l[6:].split('|'); P = dict(id=a[0], no=a[1], title=a[2], c=a[3], sub=a[4], k={'摘要': '0', '附录': 'A'}.get(a[1], a[1])); sec = 0; n = {}; opened = True; toc.append((P, [])); refs['part:' + a[0]] = a[1] if P['k'] != a[1] else f'第 {a[1]} 篇'
            o.append(f'<section class="part" id="{a[0]}" style="--c:var(--{a[3]})" data-p="{E(a[1])}|{E(a[2])}"><header class="ph"><div><p class="no">{E(a[1]) if a[1] in ("摘要", "附录") else "第 " + E(a[1]) + " 篇"}</p><h2>{E(a[2])}</h2><p class="su">{E(a[4])}</p></div></header><div class="pb">')
        elif l.startswith('#lead '): o.append(f'<p class="lead">{inl(l[6:])}</p>')
        elif l.startswith('#keys '): o.append('<dl class="keys">' + ''.join(f'<div><dt>{inl(k.split("=", 1)[1])}</dt><dd>{inl(k.split("=", 1)[0])}</dd></div>' for k in l[6:].split('|')) + '</dl>')
        elif l.startswith('## '):
            m = re.match(r'## (.*?) \{([\w-]+)\}$', l); assert m, l
            sec += 1; sub = 0; s = f'{P["k"]}.{sec}'; refs['sec:' + m[2]] = '§' + s; toc[-1][1].append((s, m[1], m[2])); o.append(f'<h3 id="sec-{m[2]}"><a class="an" href="#sec-{m[2]}" aria-label="本节的链接">#</a><span>{s}</span>{inl(m[1])}</h3>')
        elif l.startswith('### '): o.append(f'<h4>{inl(l[4:])}</h4>')
        elif l.startswith('!table '):
            c = cap('tab', '表', l[7:]); T = []
            while i < len(src) and src[i].startswith('|'): T.append([x.strip() for x in src[i].strip().strip('|').split('|')]); i += 1
            assert T and all(len(r) == len(T[0]) for r in T), (l, [len(r) for r in T]); o.append(f'<div class="tb">{c}{table(T[0], T[1:])}</div>')
        elif l.startswith('!fig '): f, _, rest = l[5:].partition(' '); c = cap('fig', '图', rest); o.append(f'<figure>{getattr(figures, "fig_" + f)()}{c}</figure>')
        elif l.startswith('!src '): o.append(f'<p class="src">来源：{inl(l[5:])}</p>')
        elif l.startswith('!note '): o.append(f'<aside>{inl(l[6:])}</aside>')
        elif l.startswith('!data '):
            f, _, rest = l[6:].partition(' '); o.append(f'<div class="tb">{cap("tab", "表", rest) if rest else ""}{globals()["d_" + f]()}</div>')
        elif re.match(r'- |\d+\. ', l):
            t = 'ul' if l[0] == '-' else 'ol'; L = [re.sub(r'^(- |\d+\. )', '', l)]
            while i < len(src) and re.match(r'- |\d+\. ', src[i]): L.append(re.sub(r'^(- |\d+\. )', '', src[i])); i += 1
            o.append(f'<{t}>' + ''.join(f'<li>{inl(x)}</li>' for x in L) + f'</{t}>')
        else: o.append(f'<p>{inl(l)}</p>')
    o.append('</div></section>'); return ''.join(o), toc
walk(0); figures.Svg.ids = figures.itertools.count(1); used.clear(); body, toc = walk(1)
left = set(re.findall(r'\{\{.*?\}\}', body)); assert not left, left
nav = ''.join(f'<div class="tg" style="--c:var(--{p["c"]})"><a class="tp" href="#{p["id"]}"><b>{E(p["no"])}</b>{E(p["title"])}</a>' + ''.join(f'<a href="#sec-{i}">{E(s)} {E(re.sub("[*`]", "", t))}</a>' for s, t, i in S) + '</div>' for p, S in toc)
quick = ''.join(f'<a href="#{p["id"]}" style="--c:var(--{p["c"]})">{E(V["short"][p["id"]])}</a>' for p, S in toc)
report = f'<div class="rep"><nav class="bar" aria-label="各篇">{quick}</nav><div class="wrap"><nav class="toc" aria-label="目录">{nav}</nav><main>{body}</main></div></div>'
v = hashlib.sha256(b''.join(open(H + '../' + f, 'rb').read() for f in ('style.css', 'page.js'))).hexdigest()[:8]; shell = open(H + 'template.html').read()
def write(f, lang, up, title, desc, rep, foot):
    figures.Svg.ids = figures.itertools.count(1000); p = shell
    for k, x in dict(HOME=home.home(lang), REPORT=rep, FOOT=foot, LANG='zh-CN' if lang == 'zh' else 'en', TITLE=E(title), DESC=E(desc), URL=home.SITE + f.replace('index.html', ''), SITE=home.SITE, UP=up, V=v).items(): assert f'<!--{k}-->' in p, k; p = p.replace(f'<!--{k}-->', x)
    p = re.sub(r'(?<=\d) (?=(?:%|MHz|GB/s|MB/s|MB|KB|GB|ns|ms|LUT|DSP|µs|Hz|kHz|Mpixel/s)(?![A-Za-z]))', '\u00a0', p)          # a number stays with its unit
    os.makedirs(os.path.dirname(H + '../' + f) or '.', exist_ok=True); open(H + '../' + f, 'w').write(p); return len(p.encode()) // 1024
a = write('index.html', 'zh', '', 'KU5P x86 PC：单片 FPGA 上的乱序 x86 计算机', home.T['zh']['sub'], report, f'<p>{E(home.T["zh"]["foot"])}</p><p>{E(V["foot"])}</p>')
c = write('en/index.html', 'en', '../', 'KU5P x86 PC: an out-of-order x86 computer in one FPGA', home.T['en']['sub'], '', f'<p>{E(home.T["en"]["foot"])}</p>')
print(f'{a} KB, English {c} KB; {len(toc)} parts, {sum(len(S) for _, S in toc)} sections, {sum(k[:3] == "tab" for k in refs)} tables, {sum(k[:3] == "fig" for k in refs)} figures; links to GitHub {report.count(home.GH)}')
