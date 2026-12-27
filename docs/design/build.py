#!/usr/bin/env python3
"""build.py: makes docs/index.html out of template.html, facts.json (numbers with their sources) and voodoo.json (the 3D card).
The page is one file, with its data inside; its pictures are in docs/design/img. Run it again after a change of any of the three."""
import json, os, re
H = os.path.dirname(os.path.abspath(__file__)) + '/'
J, V = json.load(open(H + 'facts.json')), json.load(open(H + 'voodoo.json'))
A, B, R = J['architecture'], J['benchmarks'], J['resources_timing']
val = lambda x: x['value'] if isinstance(x, dict) and 'value' in x else x
def num(x):
    if isinstance(x, list): return ' / '.join(num(i) for i in x)
    if isinstance(x, dict): return '、'.join(f'{k} {num(v)}' for k, v in x.items())
    if isinstance(x, float): return f'{x:,.4g}' if abs(x) < 1000 else f'{x:,.0f}'
    return f'{x:,}' if isinstance(x, int) and not isinstance(x, bool) else str(x)
def text(x):                                        # a value with its unit
    u = x.get('unit') or ''; u = '' if u == '文字' else u
    return num(x['value']) + ('' if not u or u[0] in '（(%' else ' ') + u

# ---- first screen: what lies on the chip ----
mod = {m['module'].split()[-1]: m['value'] for m in A['area_by_module']}
mod.update(V['chip']['mod']); total = V['chip']['total']; cpu = V['chip']['cpu']
parts = [('乱序后端', '后端', mod['u_be'], 'cpu'), ('取指译码', '取指', mod['u_fe'], 'cpu'), ('浮点与 MMX', '浮点', mod['u_fpu'], 'cpu'), ('装载存储', '存取', mod['u_lsu'], 'cpu'), ('系统单元', '系统', mod['u_sys'], 'cpu'),
         ('数据缓存', 'L1D', mod['u_l1d'], 'cpu'), ('分支预测', '预测', mod['u_bpu'], 'cpu'), ('二级缓存', 'L2', mod['u_l2'], 'cpu'), ('TLB', 'TLB', mod['u_mmu'], 'cpu'), ('乘除', '乘除', mod['u_muldiv'], 'cpu')]
rest_cpu = cpu - sum(p[2] for p in parts)
parts += [('处理器其余', '其余', rest_cpu, 'cpu'), ('Voodoo 3D 显卡', 'Voodoo', V['chip']['voodoo'], 'gfx'), ('S3 显卡', 'S3', V['chip']['s3'], 'gfx'), ('DDR4 接口', 'DDR4', V['chip']['ddr4'], 'mem')]
rest = total - sum(p[2] for p in parts)
parts += [('外设与互连', '外设', rest, 'io'), ('空闲', '空闲', 216960 - total, 'free')]
D = {'chip': [dict(n=n, s=s, v=v, c=c) for n, s, v, c in parts], 'keys': V['keys']}

# ---- results ----
D['groups'] = [dict(n=n, v=v) for n, v in V['groups']]
D['groupnote'] = V['groupnote']
D['main'] = []
for sec in ('main', 'new_games', 'disk', 'reference'):
    for r in B[sec]:
        if r['status'] in ('doubtful', 'not_comparable'): continue
        a, b = val(r.get('v64')), val(r.get('s34i'))
        if b is None: continue
        note = r.get('note') or ''
        if r['status'] == 'timer_limited': note = '游戏自己限速，不反映处理器快慢'
        unit = (r.get('s34i') or {}).get('unit') or ''
        name = r['name'].replace(', fps', '').replace(', s', '').replace(', MIPS', '').replace('（秒）', '').replace('（fps）', '')
        D['main'].append(dict(g=r['group'], n=name, a=a, b=b, u='秒' if unit == 's' else unit, low=bool(r['lower_is_better']), p=r.get('gain_percent') if a is not None else None, st='timer' if r['status'] == 'timer_limited' else 'ok', note=note))
D['progress'] = [dict(n=s['name'], u='秒' if s['unit'] == 's' else s['unit'], low=s['lower_is_better'], p=[dict(r=p['release'], v=p['value']) for p in s['points']]) for s in B['progress']['series'] if any(p['release'] == 'v6.4' for p in s['points'])]
D['realnote'] = '“折合”是把本机成绩放进同一系列真机之间按主频插值，只说明这个程序跑得像多少 MHz。真机成绩来自公开资料。'
D['real'] = [dict(p=r['program'], v=val(r.get('s34i') or r['s33']), u=r['unit'], n=r['neighbours'], e=r['equivalent']) for r in B['real_processors']['rows']]

# ---- the 3D card ----
D['voodoo'] = V['page']

# ---- the processor ----
short = ['取指、译码、微指令缓存', '六张 TAGE 表、间接跳转、返回栈', '64 项重排序、16 个检查点', '七个队列、三个整数口', '两条 80 位流水、MMX', '16＋16 项、两级缓存', '8,192 项二级 TLB', '特权、分页、异常']
D['pipe'] = []
for b, s in zip(A['core'], short):
    items = []
    for i in b['items']:
        o = i.get('v64'); o = dict(o, unit=re.sub(r'（.*）$', '', o.get('unit') or '')) if o and o.get('unit') == i.get('unit') else o; o = text(o) if o and o.get('value') not in (None, i['value']) else ''; o = '没有' if o.startswith('0 ') or o == '0' else o
        items.append(dict(n=i['name'], v=text(i), o=('原来 ' + o) if o else '', l='' if i['label'] == '[RTL]' else i['label']))
    D['pipe'].append(dict(n=b['block'], s=s, items=items))

# ---- the system ----
D['sys'] = V['sys']; D['ddr'] = V['ddr']; D['ddrnote'] = V['ddrnote']
D['pcmap'] = [[r['range'], r['what']] for r in A['memory_map']['pc']] + [['E4000000h ～ E4FFFFFFh', 'Voodoo 的 BAR0（16 MB），复位后就在这里']]
D['clocks'] = V['clocks']

# ---- changes ----
D['changes'] = []
for c in J['optimisations']:
    e = []
    for x in c['effects']:
        old = x.get('old'); u = x.get('unit') or ''; u = '' if u == '文字' else u; ch = x.get('change')
        e.append(dict(m=x['metric'], v=(num(old) + ' → ' if old is not None else '') + num(x['value']) + (' ' + u if u and u[0] != '%' else u) + (f'（{ch}）' if ch else ''), l=x['label']))
    D['changes'].append(dict(t=c['title'], k=V['best'].get(c['id'], ''), kl=V['best_label'].get(c['id'], '[仿]'), s=c['slow'], d=c['done'], e=e, note=c.get('note', ''), r=f"首次上板：{c['first_on_board']}　提交：{'、'.join(c['commits'])}"))
D['changes'] = V['changes'] + D['changes']
D['nogo'] = J['method']['upper_bounds']

# ---- defects, method ----
D['bugtitle'], D['buglead'] = V['bugtitle'], V['buglead']
D['bugs'] = [dict(t=b['title'], s=b['symptom'], c=b['cause'], h=b['how_found'], f=f"{'原版就有' if b['origin'] == '原版' else b['origin']}；修复：{b['fix']}") for b in V['bugs'] + J['bugs']['instructive'] if b['id'] not in V['bugs_left_out']]
D['mfacts'], D['gates'], D['refs'] = V['mfacts'], V['gates'], V['refs']

# ---- resources ----
D['areatitle'] = V['areatitle']
D['rel'] = [dict(r=r['release'], w=r['what'], c=val(r['clock']), l=val(r['LUT']), b=val(r['BRAM']), d=val(r['DSP']), s=val(r['timing']['WNS'])) for r in R['releases']] + V['releases']

# ---- code ----
D['tree'], D['cmds'] = V['tree'], V['cmds']
D['games'] = V['games3d'] + [dict(n=g['name'], k=g['kind'] if 'kind' in g else list(g.values())[1], m=list(g.values())[2], s=list(g.values())[3], r=list(g.values())[4]) for g in J['games_list']]
D['lim'], D['next'], D['foot'] = V['limits'], V['next'], V['foot']

page = open(H + 'template.html').read().replace('/*DATA*/null', json.dumps(D, ensure_ascii=False, separators=(',', ':')).replace('</', '<\\/'))
open(H + '../index.html', 'w').write(page)
print(len(page) // 1024, 'KB;', len(D['main']), 'rows,', len(D['changes']), 'changes,', len(D['bugs']), 'defects')
