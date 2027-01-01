"""Corpus D2 sans fournisseur. Référence, mutant, oracle externe, puis admission et vérification main."""
from pathlib import Path
import argparse, csv, hashlib, json, subprocess as sp, tempfile, time
assert __debug__
here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser()
ap.add_argument('--repo',type=Path,default=Path('/tmp/nfc27/main'))
ap.add_argument('--out',type=Path,default=here.parent/'results/architecture_d2.json')
a=ap.parse_args()
sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
code=here/'architecture_d2.nim'
result={'candidate':'main','sha':'10a1b48c9404950ad531e198e226d9785a709b24','mode':'native module probe, offline, independent programs','probe_sha256':sha(code),'cost_usd':0,'tests':{}}
from architecture_d2_fixtures import corpus, write_tree, pin
def box(folder,argv,probe=False):
    wrap=['bwrap','--unshare-all','--die-with-parent','--new-session']
    for d in ['/usr','/lib','/lib64','/bin','/etc/alternatives']: wrap+=['--ro-bind',d,d]
    wrap+=['--proc','/proc','--dev','/dev','--tmpfs','/tmp','--bind',str(folder),'/work','--chdir','/work']
    if probe:wrap+=['--ro-bind',str(binary),'/probe']
    start=time.monotonic()
    p=sp.run(wrap+['--']+argv,env=env,capture_output=True,timeout=40)
    return dict(cmd=argv,rc=p.returncode,out=p.stdout.decode(),err=p.stderr.decode()[-1500:],ms=round(1000*(time.monotonic()-start)))
def trial(folder,argv,x,prebuilt=None):
    cmd=argv+[str(x)]
    args=['/probe',json.dumps({'schema':'nimfactory.command-case/0.1','argv':cmd,'exit_code':0,'timeout_ms':10000,'stdout_exact':str(3*x+4)+'\n'})]
    if prebuilt:args.append(json.dumps(prebuilt+[str(x)]))
    record=box(folder,args,True)
    if record['rc']:raise ValueError(record)
    return dict(argv=cmd,ms=record['ms'],**json.loads(record['out']))
with tempfile.TemporaryDirectory(prefix='nf-d2-') as tmp:
    work=Path(tmp)
    env={'PATH':'/usr/bin:/bin','HOME':'/tmp','LANG':'C.UTF-8','NIMFACTORY_ALLOW_NETWORK':'0','NIMFACTORY_DISABLE_KEYS_FILE':'1','PYTHONDONTWRITEBYTECODE':'1'}
    binary=work/'probe'
    cmd=['nim','c','--parallelBuild:2','--hints:off','-d:ssl','--noNimblePath','--nimcache:'+str(work/'cache'),'-o:'+str(binary)]
    cmd+=['--path:'+str(a.repo/d) for d in ['src','vendor/NimAgentLibrary/src','vendor/nimgraph/src']]
    sp.run(cmd+[str(code)],cwd=work,env={**env,'HOME':tmp,'PATH':'/usr/local/bin:/usr/bin:/bin'},check=True,timeout=180)
    result['binary_sha256']=sha(binary)
    result['toolchain']={t:box(work,[t,'--version'])['out'].splitlines()[0] for t in ['tsc','node','gcc','g++','cargo','rustc','python3']}
    tasks=[]
    for label,k in [('reference',3),('mutant',2)]:
        for name,files,build,run,probes in corpus(k):
            folder=work/name/label
            write_tree(folder,files)
            t=result['tests'].setdefault(name,{})
            r=t[label]=dict(files={f:sha(folder/f) for f in files},build=[box(folder,c) for c in build],oracle=[])
            assert all(b['rc']==0 for b in r['build']),r
            for x in [0,-7,19,87]:
                rec=box(folder,run+[str(x)])
                rec['pass']=rec['out']==f'{3*x+4}\n' and rec['rc']==0 and rec['err']==''
                r['oracle'].append(rec)
                assert rec['pass']==(k==3 or x==0) and rec['rc']==0,rec
            tasks.append((folder,r,run,probes,name,label))
    for folder,r,run,probes,name,label in tasks:
        if label=='reference':
            r['source_probes']=[trial(folder,p,0) for p in probes]
        r['runs']=[trial(folder,run,x,run) for x in [0,8]]
        if label=='reference' and name in ['Binary','Pinned','Rust']:
            if name=='Binary':
                (folder/'factor.bin').write_bytes(b'\x00\x01\x04\x7f')
                r['tamper']=box(folder,run+['19'])
                assert r['tamper']['out']!='61\n'
            elif name=='Pinned':
                (folder/'vendor/delta.py').write_text(pin+'# drift')
                r['tamper']=box(folder,run+['19'])
                assert r['tamper']['rc']!=0
            else:
                p=folder/'vendor/delta/Cargo.toml'
                p.write_text(p.read_text().replace('1.0.0','1.0.1'))
                r['tamper']=box(folder,['cargo','build','--offline','--locked'])
                assert r['tamper']['rc']!=0
a.out.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
with a.out.with_suffix('.csv').open('w',newline='') as f:
    w=csv.writer(f)
    w.writerow(['sha','scenario','candidate_file_set','oracle_ok','oracle_total','entry','admitted','reason','public_x','typed_run','trusted_host_run'])
    for name,t in result['tests'].items():
        for label,r in t.items():
            for record in r.get('source_probes',[])+r['runs']:
                w.writerow([result['sha'],name,label,sum(z['pass'] for z in r['oracle']),len(r['oracle']),' '.join(record['argv'][:-1]),record['admitted'],record['code'],record['argv'][-1],*(record.get(key,{}).get('outcome','') for key in ['typed_run','trusted_host_run'])])
