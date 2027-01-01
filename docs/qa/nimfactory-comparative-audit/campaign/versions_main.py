"""Contrôles hôte du module local_delivery de main. Lance un harnais compilé, sans modifier main."""
from pathlib import Path
import argparse, subprocess as sp, tempfile, json, hashlib, time
args=argparse.ArgumentParser()
args.add_argument('--repo',type=Path,default=Path('/tmp/nfc27/main'))
here=Path(__file__).resolve().parent
args.add_argument('--out',type=Path,default=here.parent/'results/versions_main.json')
a=args.parse_args()
sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
code=here/'versions_main.nim'
result={'candidate':'main','sha':'10a1b48c9404950ad531e198e226d9785a709b24','mode':'module','probe_sha256':sha(code),'cost_usd':0,'tests':{}}
with tempfile.TemporaryDirectory(prefix='nfc-delivery-') as td:
    work=Path(td)
    env={'PATH':'/usr/local/bin:/usr/bin:/bin','HOME':td,'LANG':'C.UTF-8','GIT_ALLOW_PROTOCOL':'file','GIT_CONFIG_NOSYSTEM':'1','GIT_AUTHOR_NAME':'NFC','GIT_COMMITTER_NAME':'NFC','GIT_AUTHOR_EMAIL':'audit@example.invalid','GIT_COMMITTER_EMAIL':'audit@example.invalid','GIT_AUTHOR_DATE':'2025-01-01T10:00:00Z','GIT_COMMITTER_DATE':'2025-01-01T10:00:00Z','NIMFACTORY_DISABLE_KEYS_FILE':'1'}
    binary=work/'probe'
    cmd=['nim','c','--parallelBuild:2','--hints:off','-d:ssl','--noNimblePath','--nimcache:'+str(work/'cache'),'-o:'+str(binary)]
    cmd+=['--path:'+str(a.repo/d) for d in ['src','vendor/NimAgentLibrary/src','vendor/nimgraph/src']]
    sp.run(cmd+[str(code)],cwd=work,env=env,check=True)
    result['binary_sha256']=sha(binary)
    for mode in ['regular','nogit','rollback','owner','head','stale','collision','dirty','index','denied','oracle','mode','linked','mutant']:
        folder=work/mode
        base=folder/'base'
        root=base
        cand=folder/'candidate'
        cand.mkdir(parents=True)
        base.mkdir()
        (base/'shift.txt').write_text('0\n')
        (base/'notes.txt').write_text('stable\n')
        def git(*args):
            return sp.run(['git',*args],cwd=root,env=env,check=True,capture_output=True,timeout=4).stdout.decode().strip()
        if mode!='nogit':
            git('init','-q','-b','primary')
            git('add','.')
            git('commit','-qm','base')
        if mode=='linked':
            git('worktree','add','-qb','trial','../linked','HEAD')
            root=folder/'linked'
        if mode in ['dirty','index','regular']:
            (root/'user.txt').write_text('user\n')
            if mode=='index':git('add','user.txt')
        (cand/'shift.txt').write_text('3\n' if mode=='mutant' else '1\n')
        (cand/'new.txt').write_text('payload\n')
        (cand/'notes.txt').write_text('stable\n')
        oracle=folder/'oracle.py'
        oracle.write_text("""import sys
from pathlib import Path
r=Path(sys.argv[1])
ok=(r/'shift.txt').read_bytes()==b'1\\n' and (r/'new.txt').read_bytes()==b'payload\\n' and (r/'notes.txt').read_bytes()==b'stable\\n'
if 'deny' in sys.argv and (r/'.git').exists():ok=False
print('PASS' if ok else 'FAIL')
"""+('' if mode!='denied' else """if (r/'.git').exists():sys.exit(1)
"""))
        def precheck(p):
            x=sp.run(['python3',str(oracle),str(p)],env=env,capture_output=True)
            return x.returncode==0 and x.stdout==b'PASS\n'
        assert precheck(cand)==(mode!='mutant') and not precheck(root)
        # Exécution isolée avec lectures limitées, sans réseau, sans programme fourni par le dépôt.
        run=['/usr/bin/bwrap','--unshare-all','--die-with-parent','--proc','/proc','--dev','/dev','--tmpfs','/tmp']
        for f in ['/usr','/lib','/lib64','/bin','/etc/passwd','/etc/group']:
            run+=['--ro-bind',f,f]
        run+=['--ro-bind',str(binary),'/probe','--bind',str(folder),str(folder),'--chdir',str(folder),'--','/probe',str(root),str(cand),str(oracle),mode]
        t=time.monotonic()
        x=sp.run(run,env=env,timeout=20,capture_output=True)
        item={'wall_s':round(time.monotonic()-t,4),'returncode':x.returncode,'stderr':x.stderr.decode(),'observation':json.loads(x.stdout or '{}'),
             'files':{f.name:f.read_text() for f in sorted(root.glob('*.txt'))},'executable':bool((root/'shift.txt').stat().st_mode & 0o100)}
        if (root/'.git').exists():
            item['status']=git('status','--porcelain')
            item['history']=git('log','--format=%s').splitlines()
            item['branch']=git('branch','--show-current')
        if mode=='linked':item['origin']=(base/'shift.txt').read_text()
        result['tests'][mode]=item
        print(mode,item['observation'].get('refused',item['observation'].get('delivery')),item['files'],item.get('branch'))
    a.out.write_text(json.dumps(result,ensure_ascii=False,indent=2).replace(td,'<TMP>')+'\n')
