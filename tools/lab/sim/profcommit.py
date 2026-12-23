"""profcommit.py: commit the profiler on clk3, merge into claude-perf (fast forward)"""
import subprocess, sys
from ku import *
D = S + '/v/clk3'
def git(d, *a):
    r = subprocess.run(['git', '-C', d, *a], capture_output=True, text=True)
    if r.returncode: print(r.stdout, r.stderr); sys.exit(f'git {a[:3]} failed')
    return r.stdout.strip()
git(D, 'add', '-u'); git(D, 'commit', '-q', '-m', 'JTAG: address at the head of the ROB, ku5_jtag_probe.py --profile\n\nAbout 3000 samples a second: where the software on the board spends its time.\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>')
s = git(W, 'status', '--short', '--untracked-files=no'); print('work tree:', s or 'clean')
if s.strip() == 'M docs/WIN98-NOTES.md': git(W, 'commit', '-q', '-am', 'Notes: pictures of the DOS games on s14, v6.4 baseline of the Windows games, all scenes, sound\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>')
git(W, 'merge', '--no-ff', '-m', 'Merge clk3: profiler by JTAG\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>', 'clk3'); print(git(W, 'log', '--oneline', '-4'))
