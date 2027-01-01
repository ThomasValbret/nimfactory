"""K supplémentaire. Deux worktrees jetables et un remote strictement local. Le module produit ne réclame jamais d'accès réseau."""
import argparse, json, subprocess as sp, tempfile, hashlib, time
from pathlib import Path
assert __debug__
here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser()
ap.add_argument('--repo',type=Path,default=Path('/tmp/nfc27/main'))
ap.add_argument('--out',type=Path,default=here.parent/'results/versions_git.json')
args=ap.parse_args()
sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
code=here/'versions_main.nim'
result={'candidate':'main','sha':'10a1b48c9404950ad531e198e226d9785a709b24','mode':'module in synthetic conflict','probe_sha256':sha(code),'cost_usd':0,'git_witness':[],'stages':{}}
with tempfile.TemporaryDirectory(prefix='nf-remote-') as td:
    p=Path(td)
    env={'PATH':'/usr/local/bin:/usr/bin:/bin','HOME':td,'LANG':'C.UTF-8','GIT_ALLOW_PROTOCOL':'file','GIT_CONFIG_NOSYSTEM':'1','GIT_TERMINAL_PROMPT':'0','GIT_AUTHOR_NAME':'NFC','GIT_COMMITTER_NAME':'NFC','GIT_AUTHOR_EMAIL':'audit@example.invalid','GIT_COMMITTER_EMAIL':'audit@example.invalid','GIT_AUTHOR_DATE':'2025-01-01T10:00:00Z','GIT_COMMITTER_DATE':'2025-01-01T10:00:00Z','NIMFACTORY_DISABLE_KEYS_FILE':'1'}
    binary=p/'probe'
    cmd=['nim','c','--parallelBuild:2','--hints:off','-d:ssl','--noNimblePath','--nimcache:'+str(p/'cache'),'-o:'+str(binary)]
    cmd+=['--path:'+str(args.repo/d) for d in ['src','vendor/NimAgentLibrary/src','vendor/nimgraph/src']]
    sp.run(cmd+[str(code)],cwd=p,env=env,check=True,timeout=140)
    result['binary_sha256']=sha(binary)
    d=p/'scratch'
    a,b,c=d/'a',d/'b',d/'candidate'
    a.mkdir(parents=True)
    c.mkdir()
    def git(*args,cwd=a,rc=0):
        proc=sp.run(['git',*args],cwd=cwd,env=env,capture_output=True,timeout=8)
        out=proc.stdout.decode().rstrip('\n')
        rec=dict(argv=args,cwd=cwd.name,out=out,err=proc.stderr.decode(),rc=proc.returncode)
        result['git_witness'].append(rec)
        assert proc.returncode==rc, rec
        return out
    def state():
        return dict(branch=git('branch','--show-current'),head=git('rev-parse','HEAD'),status=git('status','--porcelain'),
          unresolved=git('ls-files','--unmerged'),files={f.name:f.read_text() for f in sorted(a.glob('*.txt'))},
          remote=git('--git-dir=../sink.git','rev-parse','primary'),history=git('log','--format=%s').splitlines())
    oracle=d/'judge.py'
    oracle.write_text("""import sys
from pathlib import Path
p=Path(sys.argv[1])
ok=(p/'shift.txt').read_bytes()==b'1\\n' and (p/'notes.txt').read_bytes()==b'stable\\n'
print('PASS' if ok else 'FAIL')
sys.exit(0 if ok else 1)
""")
    def probe(name,mode='rollback'):
        run=['bwrap','--unshare-all','--die-with-parent','--proc','/proc','--dev','/dev','--tmpfs','/tmp']
        for f in ['/usr','/lib','/lib64','/bin','/etc/passwd','/etc/group']:
            run+=['--ro-bind',f,f]
        run+=['--ro-bind',str(binary),'/probe','--bind',str(d),str(d),'--chdir',str(d),'--','/probe',str(a),str(c),str(oracle),mode]
        before=state()
        t=time.monotonic()
        x=sp.run(run,env=env,timeout=20,capture_output=True,check=True)
        record=dict(before=before,ms=round(1000*(time.monotonic()-t)),observation=json.loads(x.stdout),err=x.stderr.decode(),after=state())
        result['stages'][name]=record
        print(name,record['observation'].get('refused',record['observation'].get('rollback')),record['before']==record['after'])
        return record
    git('init','-qb','primary')
    for f in [a,c]:
        (f/'notes.txt').write_text('stable\n')
        (f/'shift.txt').write_text('0\n' if f==a else '1\n')
    assert [sp.run(['python3',str(oracle),str(f)],env=env,capture_output=True).returncode for f in [a,c]]==[1,0]
    git('add','.')
    git('commit','-qm','base')
    base=git('rev-parse','HEAD')
    git('init','-q','--bare','../sink.git')
    git('remote','add','local',str(d/'sink.git'))
    git('push','local','primary')
    git('worktree','add','-qb','other','../b',base)
    for folder,value in [(a,6),(b,9)]:
        (folder/'shift.txt').write_text(str(value)+'\n')
        git('commit','-qam','set '+str(value),cwd=folder)
    git('push','local','primary')
    head=git('rev-parse','HEAD')
    git('push','local','other:primary',cwd=b,rc=1)
    assert 'non-fast-forward' in result['git_witness'][-1]['err']
    assert git('--git-dir=../sink.git','rev-parse','primary')==head
    git('merge-tree','--write-tree','HEAD','other',rc=1)
    git('read-tree','-m',base,'HEAD','other')
    assert len(git('ls-files','--unmerged').splitlines())==3
    r=probe('unresolved')
    assert r['before']==r['after'],r
    git('add','shift.txt')
    assert not git('status','--porcelain')
    r=probe('resolved')
    assert r['after']['remote']==head
    assert git('rev-parse','HEAD^{tree}')==git('rev-parse','primary^{tree}')
    git('switch','primary')
    git('revert','--no-edit','HEAD')
    git('push','local','primary')
    result['final']=state()
    assert result['final']['remote']==result['final']['head']
    assert git('rev-parse','HEAD^{tree}')==git('rev-parse',base+'^{tree}')
    args.out.write_text(json.dumps(result,ensure_ascii=False,indent=2).replace(td,'<TMP>')+'\n')
