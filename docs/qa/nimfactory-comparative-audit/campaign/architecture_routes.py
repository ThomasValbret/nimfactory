"""Entrée manuelle main. Admission réelle par CLI, sans génération, douze graphes isolés."""
import argparse, tempfile, subprocess as sp, json, hashlib, time
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('--binary',type=Path,default=Path('/tmp/nfc27/main/build/nimfactory_cli'))
p.add_argument('--out',type=Path,default=Path(__file__).resolve().parents[1]/'results/architecture_routes.json')
a=p.parse_args()
binary=a.binary.resolve()
doc={'candidate':'main','sha':'10a1b48c9404950ad531e198e226d9785a709b24','binary_sha256':hashlib.sha256(binary.read_bytes()).hexdigest(),'api_spend':0,'routes':{}}
def call(cmd,*extra):
    args=['project',cmd,'--store','/work/control.sqlite','--cwd','/work/repo','--project-id','p','--command-id','c'+str(len(case['calls'])),*extra]
    t=time.monotonic()
    proc=sp.run(['bwrap','--unshare-all','--die-with-parent','--ro-bind','/usr','/usr','--ro-bind','/bin','/bin','--ro-bind','/lib','/lib','--ro-bind','/lib64','/lib64','--dev','/dev','--proc','/proc','--tmpfs','/tmp','--ro-bind',str(binary),'/cli','--bind',d,'/work','--chdir','/work','--','/cli',*args],
        env=dict(PATH='/usr/bin:/bin',HOME='/tmp',LANG='C.UTF-8',NIMFACTORY_ALLOW_NETWORK='0',NIMFACTORY_DISABLE_KEYS_FILE='1'),timeout=12,capture_output=True)
    parsed=json.loads(proc.stdout or '{}')
    case['calls'].append({'args':args,'status':proc.returncode,'stderr':proc.stderr.decode(),'response':parsed,'seconds':round(time.monotonic()-t,4)})
    print(name,cmd,proc.returncode,parsed.get('verdict'),parsed.get('message'),str(parsed.get('framing_questions')))
    return parsed
def port(version='1'):return dict(name='records',schema='records/'+version,required=True)
def node(kind,id,dep=None,**kw):return dict(kind=kind,id=id,title=id,depends_on=dep or [],**kw)
questions=['Format de stockage ?','Destination ?']
for name in ['valid','missing','mismatch','alias_first','alias_last','cycle','unknown','framing_none','framing_partial','framing_blank','framing_full','hypothesis']:
    with tempfile.TemporaryDirectory() as d:
        path=Path(d)
        (path/'repo').mkdir()
        s=node('prep','src',evidence_ports=[port()] if name!='missing' else [])
        alt=node('prep','other',evidence_ports=[port('2')])
        consumer=node('coder','build',['src'],dependency_ports=[port('2' if name=='mismatch' else '1')])
        end=node('decision','end',['build'])
        nodes=[s,consumer,end]
        if name in ['alias_first','alias_last']:
            nodes.insert(0 if name=='alias_first' else 1,alt)
            end['depends_on'].append('other')
        if name=='unknown':consumer['depends_on']=['ghost']
        if name=='cycle':s['depends_on']=['build']
        if name.startswith('framing'):s['framing_questions']=questions
        if name=='hypothesis':s['hypothesis']='Sortie locale'
        objective='Transformer les mesures de température en rapport.'
        rec=dict(schema='nimfactory.typed-recipe/0.1',recipe_id='weather',version=1,objective=objective,nodes=nodes)
        (path/'recipe.json').write_text(json.dumps(rec))
        case=doc['routes'][name]={'fixture':rec,'calls':[]}
        call('create','--objective',objective)
        j=call('attach-recipe','--typed-recipe','/work/recipe.json')
        if name.startswith('framing') and name!='framing_none':
            ans=[dict(question=q,answer='   ' if name=='framing_blank' else v) for q,v in zip(questions,['CSV','local'])]
            if name=='framing_partial':ans=ans[:1]
            call('clarify','--clarify-answers',json.dumps(ans))
        call('publish-revision')
a.out.write_text(json.dumps(doc,indent=2,ensure_ascii=False)+'\n')
