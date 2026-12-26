#!/usr/bin/env python3
"""Compare the code of two source trees without their comments and white space.

  samecode.py <treeA> <treeB> [-v]     every .sv/.svh/.v/.vh file in rtl/ and soc/
  samecode.py --self-test

A tree is a directory, or a git revision (then the files come from the repository of the other tree).
What is compared, file by file:
  - the tokens of the language: identifiers, numbers, strings, operators (longest match, so "<=" is not "< =")
  - compiler directives (`define, `ifdef, `include ...) with the rest of their line, because there the end of the line matters
  - comments that steer a tool (verilator, synthesis, synopsys, translate_off ...): they are part of the code
Exit code 0 when no file differs.
"""
import os
import re
import subprocess
import sys

DIRS = ('rtl', 'soc')
EXT = ('.sv', '.svh', '.v', '.vh')
TOOL = re.compile(r'^\s*(verilator\b|synthesis\b|synopsys\b|translate_(on|off)\b|pragma\b|xilinx\b|cadence\b|spyglass\b|vcs\b|lint\b|altera\b|quartus\b)', re.I)
LINE_DIRECTIVES = {'define', 'undef', 'ifdef', 'ifndef', 'elsif', 'else', 'endif', 'include', 'timescale', 'default_nettype', 'line',
                   'pragma', 'resetall', 'celldefine', 'endcelldefine', 'begin_keywords', 'end_keywords', 'unconnected_drive', 'nounconnected_drive'}
OPS = ['<<<=', '>>>=', '<<<', '>>>', '<<=', '>>=', '===', '!==', '==?', '!=?', '<->', '|->', '|=>', '&&&', '->>', '##', '#0', '&&', '||', '==', '!=', '<=', '>=',
       '<<', '>>', '**', '++', '--', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '~&', '~|', '~^', '^~', '->', '+:', '-:', '::', ':=', ':/', '=>', '*>', '(*', '*)', "'{", '.*']
OPS.remove('#0')
OPS.sort(key=len, reverse=True)
NUMBER = re.compile(r"(\d[\d_]*)?\s*'[sS]?[bBoOdDhH]\s*[0-9a-fA-FxXzZ_?]+|'[01xXzZ]\b|\d[\d_]*(\.\d[\d_]*)?([eE][+-]?\d+)?(?:[munpf]?s\b)?")
IDENT = re.compile(r'\\\S+|[A-Za-z_$][A-Za-z0-9_$]*')
STRING = re.compile(r'"(?:\\.|[^"\\])*"', re.S)


def scan(text):
    """Yield (kind, text, line); kind: code, directive, tool, comment."""
    i, n, line = 0, len(text), 1
    while i < n:
        c = text[i]
        if c.isspace():
            line += c == '\n'
            i += 1
            continue
        start = line
        if text.startswith('//', i):
            j = text.find('\n', i)
            j = n if j < 0 else j
            body = text[i + 2:j]
            yield ('tool' if TOOL.match(body) else 'comment', body.rstrip(), start)
            i = j
            continue
        if text.startswith('/*', i):
            j = text.find('*/', i + 2)
            if j < 0:
                raise ValueError(f'line {line}: comment without end')
            body = text[i + 2:j]
            yield ('tool' if TOOL.match(body) else 'comment', body, start)
            line += body.count('\n')
            i = j + 2
            continue
        if c == '"':
            m = STRING.match(text, i)
            if not m:
                raise ValueError(f'line {line}: string without end')
            yield 'code', m.group(), start
            line += m.group().count('\n')
            i = m.end()
            continue
        if c == '`':
            m = re.compile(r'`(\w+)').match(text, i)
            if m and m.group(1) in LINE_DIRECTIVES:
                # the logical line, with "\" continuations, its own comments removed
                out, k, instr = [], i, False
                while k < n:
                    if instr:
                        if text[k] == '\\' and k + 1 < n:
                            out.append(text[k:k + 2])
                            k += 2
                            continue
                        instr = text[k] != '"'
                        out.append(text[k])
                        k += 1
                    elif text[k] == '"':
                        instr = True
                        out.append('"')
                        k += 1
                    elif text.startswith('//', k):
                        e = text.find('\n', k)
                        e = n if e < 0 else e
                        body = text[k + 2:e]
                        cont = body.rstrip().endswith('\\')
                        yield ('tool' if TOOL.match(body) else 'comment', body.rstrip(), line)
                        k = e
                        if cont:
                            out.append(' ')
                            k += 1
                            line += 1
                    elif text.startswith('/*', k):
                        e = text.index('*/', k + 2)
                        yield 'comment', text[k + 2:e], line
                        line += text.count('\n', k, e)
                        out.append(' ')
                        k = e + 2
                    elif text.startswith('\\\n', k):
                        out.append(' ')
                        line += 1
                        k += 2
                    elif text[k] == '\n':
                        break
                    else:
                        out.append(text[k])
                        k += 1
                yield 'directive', ' '.join(''.join(out).split()), start
                i = k
                continue
            if m:
                yield 'code', m.group(), start
                i = m.end()
                continue
        m = IDENT.match(text, i)
        if m:
            yield 'code', m.group(), start
            i = m.end()
            continue
        m = NUMBER.match(text, i)
        if m and m.end() > i:
            yield 'code', ''.join(m.group().split()), start
            line += m.group().count('\n')
            i = m.end()
            continue
        for op in OPS:
            if text.startswith(op, i):
                yield 'code', op, start
                i += len(op)
                break
        else:
            yield 'code', c, start
            i += 1


def code(text):
    return [(k, ' '.join(t.split()) if k == 'tool' else t, ln) for k, t, ln in scan(text) if k != 'comment']


def is_dir(tree):
    return os.path.isdir(tree)


def files(tree, repo):
    if is_dir(tree):
        out = []
        for d in DIRS:
            for root, dirs, names in os.walk(os.path.join(tree, d)):
                dirs[:] = [x for x in dirs if not x.startswith('obj_')]
                out += [os.path.relpath(os.path.join(root, f), tree) for f in names if f.endswith(EXT) and not f.startswith('._')]
        return set(out)
    r = subprocess.run(['git', '-C', repo, 'ls-tree', '-r', '--name-only', tree, *DIRS], capture_output=True, text=True, check=True)
    return {f for f in r.stdout.splitlines() if f.endswith(EXT)}


def load(tree, repo, name):
    if is_dir(tree):
        with open(os.path.join(tree, name), 'rb') as f:
            return f.read().decode('utf-8', 'surrogateescape')
    r = subprocess.run(['git', '-C', repo, 'show', f'{tree}:{name}'], capture_output=True, check=True)
    return r.stdout.decode('utf-8', 'surrogateescape')


def compare(a, b):
    """None when the same, else a text about the first difference."""
    ta, tb = code(a), code(b)
    for x, y in zip(ta, tb):
        if x[:2] != y[:2]:
            return f'A line {x[2]}: {x[0]} {x[1]!r}   B line {y[2]}: {y[0]} {y[1]!r}'
    if len(ta) != len(tb):
        more = ta[len(tb)] if len(ta) > len(tb) else tb[len(ta)]
        return f'{len(ta)} tokens in A, {len(tb)} in B; first one more: line {more[2]} {more[1]!r}'
    return None


def self_test():
    base = '''`timescale 1ns/1ps
`define M(x) \\
   (x + 1) // body
(* ram_style = "block" *) logic [7:0] m [0:3]; // a "quote
string s = "no // comment /* here */"; /* one
two */ always @(*) if (a <= 8'h1_F) b = c ? 1'b0 : '1; // verilator lint_off WIDTH
'''
    same = [base.replace('// body', '// other text'), base.replace('// a "quote', ''), base.replace('/* one\ntwo */', '\n\n  '), base.replace('a <= ', 'a<=')]
    other = [base.replace('<=', '< ='), base.replace("8'h1_F", "8'h1_E"), base.replace('no //', 'no  //'), base.replace('WIDTH', 'CASEX'), base.replace('(x + 1)', '(x + 2)'),
             base.replace('"block"', '"ultra"'), base.replace('1ns/1ps', '1ns/1ns'), base.replace("'1;", "'1; // ").replace('// // verilator', '// was verilator'),
             base.replace('always', '//always'), base.replace('two */ always', 'two always').replace('// verilator', '*/ // verilator')]
    for t in same:
        assert compare(base, t) is None, (t, compare(base, t))
    for t in other:
        assert t != base
        assert compare(base, t) is not None, t
    print(f'self test: {len(same)} harmless changes accepted, {len(other)} changes of the code found')


def main():
    if '--self-test' in sys.argv:
        self_test()
        return 0
    args = [a for a in sys.argv[1:] if not a.startswith('-')]
    if len(args) != 2:
        print(__doc__)
        return 2
    a, b = args
    repo = a if is_dir(a) else b
    self_test()
    fa, fb = files(a, repo), files(b, repo)
    bad = 0
    for f in sorted(fa ^ fb):
        bad += 1
        print(f'ONLY IN {"A" if f in fa else "B"}  {f}')
    tokens = changed = 0
    for f in sorted(fa & fb):
        x, y = load(a, repo, f), load(b, repo, f)
        if x != y:
            changed += 1
            if '-v' in sys.argv:
                print(f'text differs  {f}')
        d = compare(x, y)
        tokens += len(code(x))
        if d:
            bad += 1
            print(f'DIFFERENT  {f}: {d}')
    print(f'{len(fa & fb)} files, {tokens} tokens compared, the text of {changed} files differs, the code of {bad} files differs')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
