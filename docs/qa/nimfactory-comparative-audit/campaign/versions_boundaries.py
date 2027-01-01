"""Trois témoins d'une attente sur le code 124, puis évolution sur source locale divergente. Sans réseau."""
from pathlib import Path
import tempfile, subprocess as sp, json, time, argparse, hashlib
a=argparse.ArgumentParser()
a.add_argument('--binary',type=Path,default=Path('/tmp/nfc27/nimfactory2/build/nf'))
a.add_argument('--out',type=Path,default=Path(__file__).resolve().parents[1]/'results/versions_boundaries.json')
opt=a.parse_args()
binary=opt.binary.resolve()
env=dict(PATH='/usr/bin:/bin',HOME='/tmp',LANG='C.UTF-8')
log=dict(candidate='nimfactory2',sha='c61d726e381c71d4dfe236f7a147155abde94ab5',mode='native replay',cost_usd=0,commands={},oracle={})
log['binary_sha256']=hashlib.sha256(binary.read_bytes()).hexdigest()
def cli(label,*args):
    t=time.monotonic()
    p=sp.run(['unshare','--net','--',str(binary),*args,'--root:'+str(reg)],env=env,cwd=work,capture_output=True,timeout=50)
    r=json.loads(p.stdout or '{}')
    log['commands'][label]=dict(argv=args,wall_s=round(time.monotonic()-t,4),status=p.returncode,error=p.stderr.decode(),response=r)
    print(label,p.returncode,r.get('status'))
    return r
def oracle(label,source):
    # Seul le fichier à exécuter est visible, aucun contrôle du banc.
    box=['bwrap','--unshare-all','--die-with-parent','--proc','/proc','--dev','/dev','--tmpfs','/tmp']
    for d in ['/usr','/lib','/lib64','/bin']:box+=['--ro-bind',d,d]
    obs=[]
    for arg in ['ok','stop']:
        try:
            p=sp.run(box+['--ro-bind',str(source),'/test.py','--chdir','/tmp','--','/usr/bin/python3','/test.py',arg],env=env,capture_output=True,timeout=1.5)
            obs.append({'returncode':p.returncode,'out':p.stdout.hex(),'err':p.stderr.hex(),'ok':(p.returncode,p.stdout,p.stderr)==((0,b'ok\n',b'') if arg=='ok' else (124,b'',b''))})
        except sp.TimeoutExpired:obs.append({'ok':False,'timeout':True})
    log['oracle'][label]=obs
    return all(r['ok'] for r in obs)
with tempfile.TemporaryDirectory() as td:
    work=Path(td)
    reg=work/'control'
    prompt='Avec ok écrire ok et LF, avec stop terminer en moins de 1,5 seconde par le code 124 sans sortie.'
    for name,effect in [('good','sys.exit(124)'),('bad','sys.exit(3)'),('hang','time.sleep(30)')]:
        source='import sys,time\nif sys.argv[1]=="stop": '+effect+'\nprint("ok")\n'
        out=work/'ref.py'
        out.write_text(source)
        assert oracle('pre_'+name,out)==(name=='good')
    sourceDir=work/'initial'
    sourceDir.mkdir()
    (sourceDir/'retained.txt').write_text('v1\n')
    for name,effect in [('good','sys.exit(124)'),('bad','sys.exit(3)'),('hang','time.sleep(30)')]:
        source='import sys,time\nif sys.argv[1]=="stop": '+effect+'\nprint("ok")\n'
        plan={'title':'deadline','intent':prompt,'entry':'test.py','profile':'python','question':'','obligations':[prompt],
              'work':[{'name':'app','paths':['test.py'],'objective':prompt,'dependencies':[]}],
              'probes':[{'name':arg,'steps':[dict(args=[arg],exit=code,stdinHex='',stdoutHex=out,stderrHex='')]} for arg,code,out in [('ok',0,'6f6b0a'),('stop',124,'')]]}
        script={'plan-0':plan,'code-app':{'files':[{'path':'test.py','content':source}]}}
        log[name]=script
        path=work/(name+'.json')
        path.write_text(json.dumps(script))
        j=cli('V21_'+name,'build','--prompt:'+prompt,'--command:deadline','--project:'+name,'--replay:'+str(path),'--import:'+str(sourceDir))
        if j.get('status')=='done':
            dest=work/('out_'+name)
            cli('export_'+name,'export','--run:'+j['run'],'--dest:'+str(dest))
            log[name+'_ok']=oracle(name,dest/'source/test.py')
        if name=='good':
            published=reg/'runs'/j['run']/'published'/'source'
            (published/'retained.txt').write_text('changed\n')
            q=cli('V22','build','--project:good','--command:v2','--prompt:'+prompt,'--replay:'+str(path))
            if q.get('status')=='done':
                target=work/'v2'
                cli('V22export','export','--run:'+q['run'],'--dest:'+str(target))
                log['retained']={'v1':(dest/'source/retained.txt').read_text(),'v2':(target/'source/retained.txt').read_text()}
    opt.out.write_text(json.dumps(log,indent=2,ensure_ascii=False).replace(td,'<TMP>')+'\n')
