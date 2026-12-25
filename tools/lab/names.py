"""names.py [dir...]: Python scripts of the project that use a name that is defined nowhere in them (a forgotten import shows only when the line runs)"""
import ast, builtins, glob, os, sys
W = os.path.realpath(os.path.dirname(os.path.abspath(__file__)) + '/../..'); D = sys.argv[1:] or [W + '/tools', W + '/sim']; bad = 0
for f in sorted(x for d in D for x in glob.glob(d + '/**/*.py', recursive=True) if '/obj' not in x):
    try: t = ast.parse(open(f, errors='replace').read())
    except SyntaxError as e: print(f'{os.path.relpath(f, W)}:{e.lineno}: {e.msg}'); bad += 1; continue
    have = set(dir(builtins)) | {'__file__', '__name__', '__doc__'}; star = False; use = {}
    for n in ast.walk(t):
        if isinstance(n, (ast.Import, ast.ImportFrom)):
            for a in n.names: star |= a.name == '*'; have.add((a.asname or a.name).split('.')[0])
        elif isinstance(n, (ast.FunctionDef, ast.ClassDef, ast.AsyncFunctionDef)): have.add(n.name)
        elif isinstance(n, ast.arg): have.add(n.arg)
        elif isinstance(n, ast.ExceptHandler) and n.name: have.add(n.name)
        elif isinstance(n, ast.Name): have.add(n.id) if isinstance(n.ctx, (ast.Store, ast.Del)) else use.setdefault(n.id, n.lineno)
        elif isinstance(n, (ast.Global, ast.Nonlocal)): have |= set(n.names)
        elif isinstance(n, (ast.MatchAs, ast.MatchStar)) and n.name: have.add(n.name)
    s = open(f, errors='replace').read()
    if star or 'exec(' in s: continue                              # (names come from elsewhere)
    for x, l in sorted(use.items(), key=lambda q: q[1]):
        if x not in have: print(f'{os.path.relpath(f, W)}:{l}: {x} is defined nowhere'); bad += 1
print('names:', 'PASS' if not bad else f'{bad} to look at'); sys.exit(bad != 0)
