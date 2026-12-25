"""dkr.py REPO TAG ARCH DIR : fetches the layers of a Docker Hub image (new token for each layer, sha256 checked, finished ones skipped)"""
import hashlib, json, os, signal, subprocess, sys
UA = 'generic-client'; repo, ref, arch, d = sys.argv[1:5]; os.makedirs(d, exist_ok=True)
me = os.getpid()
for l in subprocess.run(['ps', '-axo', 'pid=,command='], capture_output=True, text=True).stdout.splitlines():        # an older run of mine
    p, c = l.strip().split(None, 1)
    if int(p) != me and not c.startswith('/bin/zsh') and (('scripts/dkr.py get' in c and d in c) or (c.startswith('curl -A generic-client') and d in c)): print('ending', p, c[:80]); os.kill(int(p), signal.SIGTERM)


def curl(a): return subprocess.run(['curl', '-A', UA, '-s', '-S', '-L', '-m', '60'] + a, capture_output=True, text=True).stdout
def tok(): return json.loads(curl([f'https://auth.docker.io/token?service=registry.docker.io&scope=repository:{repo}:pull']))['token']
acc = ','.join('application/vnd.' + x for x in ('oci.image.index.v1+json', 'docker.distribution.manifest.list.v2+json', 'docker.distribution.manifest.v2+json', 'oci.image.manifest.v1+json'))
def man(r): return json.loads(curl(['-H', 'Authorization: Bearer ' + tok(), '-H', 'Accept: ' + acc, f'https://registry-1.docker.io/v2/{repo}/manifests/{r}']))
def sha(f): return hashlib.sha256(open(f, 'rb').read()).hexdigest()


m = man(ref)
if 'manifests' in m: m = man([x['digest'] for x in m['manifests'] if x['platform']['architecture'] == arch][0])
print('config', m['config']['digest'])
for i, l in enumerate(m['layers']):
    f = f'{d}/layer{i:02d}.tar.gz'
    for k in range(6):
        if os.path.exists(f) and os.path.getsize(f) == l['size']: break
        subprocess.run(['curl', '-A', UA, '-s', '-S', '-f', '-L', '-C', '-', '-H', 'Authorization: Bearer ' + tok(), '-o', f, f"https://registry-1.docker.io/v2/{repo}/blobs/{l['digest']}"])
    print(f, l['size'], 'OK' if os.path.exists(f) and 'sha256:' + sha(f) == l['digest'] else 'BAD', l['digest'], flush=True)
