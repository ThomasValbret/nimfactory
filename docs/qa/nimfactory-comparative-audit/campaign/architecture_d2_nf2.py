"""Compagnon pour les trois projets à entrée Python. Le rejeu est sans clé. Exécuter après architecture_d2.py."""
from architecture_d2_fixtures import corpus
import argparse, tempfile, subprocess as sp, json, time, hashlib
from pathlib import Path
assert __debug__
here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser()
ap.add_argument('--binary',type=Path,default=Path('/tmp/nfc27/nimfactory2/build/nf'))
ap.add_argument('--out',type=Path,default=here.parent/'results/architecture_d2_nf2.json')
a=ap.parse_args()
sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
raw={'candidate':'nimfactory2','sha':'c61d726e381c71d4dfe236f7a147155abde94ab5','mode':'native replay','cost_usd':0,'binary_sha256':sha(a.binary),'tests':{}}
env={'PATH':'/usr/bin:/bin','HOME':'/tmp','LANG':'C.UTF-8','TZ':'UTC'}
def cli(*args):
    start=time.monotonic()
    p=sp.run(['unshare','--net','--',str(a.binary.resolve()),*args,'--root:'+str(folder/'control')],env=env,cwd=folder,timeout=60,capture_output=True)
    return dict(response=json.loads(p.stdout or '{}'),err=p.stderr.decode(),rc=p.returncode,ms=round(1000*(time.monotonic()-start)))
def oracle(args,root):
    box=['bwrap','--unshare-all','--die-with-parent','--new-session','--proc','/proc','--dev','/dev','--tmpfs','/tmp']
    for d in ['/usr','/lib','/lib64','/bin','/etc/alternatives']:box+=['--ro-bind',d,d]
    obs=[]
    for x in [0,-7,19,87]:
        p=sp.run(box+['--ro-bind',str(root),'/app','--chdir','/tmp','--',*args,str(x)],env=env,capture_output=True,timeout=8)
        obs.append(dict(x=x,out=p.stdout.hex(),err=p.stderr.hex(),rc=p.returncode,ok=(p.returncode,p.stdout,p.stderr)==(0,f'{x*3+4}\n'.encode(),b'')))
    return obs
with tempfile.TemporaryDirectory(prefix='nf-d2-') as tmp:
    tasks=[]
    for label,k in [('reference',3),('mutant',2)]:
        for name,files,*_ in corpus(k):
            if name not in ['Polyglot','Pinned','Binary']: continue
            folder=Path(tmp)/name/label
            src=folder/'src'
            files['main.py']='import os\nos.chdir(os.path.dirname(os.path.abspath(__file__)))\n'+files['main.py']
            for rel,v in files.items():
                dest=src/rel
                dest.parent.mkdir(parents=True,exist_ok=True)
                dest.write_bytes(v if isinstance(v,bytes) else v.encode())
            r=raw['tests'].setdefault(name,{})[label]={'oracle_before':oracle(['python3','/app/main.py'],src)}
            assert all(item['ok']==(k==3 or item['x']==0) and item['rc']==0 for item in r['oracle_before']),r
            tasks.append((folder,files,r,name,label))
    for folder,files,r,name,label in tasks:
        p={'title':name,'intent':'Transformer x en 3*x+4','question':'','profile':'python','entry':'main.py',
           'obligations':['Calculer 3*x+4'], 'work':[{'name':'compute','paths':list(files),'dependencies':[],'objective':'Calculer'}],
           'probes':[{'name':'zero','steps':[{'args':['0'],'exit':0,'stdinHex':'','stdoutHex':'340a','stderrHex':''}]}]}
        r['replay']={'plan-0':p,'code-compute':{'files':[{'path':f,'content':v.decode('ascii') if isinstance(v,bytes) else v} for f,v in files.items()]}}
        (folder/'input.json').write_text(json.dumps(r['replay']))
        build=cli('build','--profile:python','--command:start','--project:'+name+label,'--prompt:Calculer 3*x+4 pour un argument entier, suivi de LF.','--replay:'+str(folder/'input.json'))
        r['build']=build
        response=build['response']
        print(name,label,response.get('status'),build['rc'],build['err'][:100])
        if response.get('status')=='done':
            r['export']=cli('export','--run:'+response['run'],'--dest:'+str(folder/'released'))
            if not r['export']['rc']:
                r['oracle_after']=oracle(['/app/bin/app'],folder/'released')
a.out.write_text(json.dumps(raw,indent=2,ensure_ascii=False)+'\n')
