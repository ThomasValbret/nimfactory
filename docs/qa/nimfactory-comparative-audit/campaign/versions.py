"""Essais de version, livraison et admission NF2. Exécuter sans -O. Git ne voit que des dépôts temporaires."""
import argparse, concurrent.futures as cf, hashlib, json, os, sqlite3, subprocess, tempfile, time
from pathlib import Path
assert __debug__
SHA = 'c61d726e381c71d4dfe236f7a147155abde94ab5'
arg=argparse.ArgumentParser()
arg.add_argument('--binary',type=Path,default=Path('/tmp/nfc27/nimfactory2/build/nf'))
arg.add_argument('--out',type=Path,default=Path(__file__).resolve().parents[1]/'results/versions_nf2.json')
opt=arg.parse_args()
binary=opt.binary.resolve()
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
raw={'candidate':'nimfactory2','sha':SHA,'binary_sha256':sha(binary),'budget_usd':0,
  'provider':'native replay','cli':{},'git_witness':[],'oracles':{},'assertions':{},'fixtures':{}}
clean={'PATH':'/usr/bin:/bin','HOME':'/tmp','LANG':'C.UTF-8','TZ':'UTC'}
def bt():
    box=['/usr/bin/bwrap','--unshare-all','--die-with-parent','--new-session','--proc','/proc','--dev','/dev','--tmpfs','/tmp']
    for d in ['/usr','/lib','/lib64','/bin','/etc/alternatives','/etc/fonts']:
        if Path(d).is_dir():box+=['--ro-bind',d,d]
    return box
def cli(name, *args):
    start=time.monotonic()
    argv=[a.replace('/work/',str(scratch)+'/') for a in args]
    p=subprocess.run(['/usr/bin/unshare','--net','--',str(binary),*argv,'--root:'+str(scratch/'control')],
                     cwd=scratch,capture_output=True,env=clean,timeout=40)
    j=json.loads(p.stdout or '{}')
    raw['cli'][name]={'argv':list(args),'seconds':round(time.monotonic()-start,5),'returncode':p.returncode,
                    'stderr':p.stderr.decode(),'response':j}
    return j
def git(*args,repo=None,rc=(0,)):
    p=subprocess.run(['git',*args],cwd=repo or g,capture_output=True,timeout=12,
        env={**clean,'HOME':str(scratch),'GIT_CONFIG_NOSYSTEM':'1','GIT_ALLOW_PROTOCOL':'file',
             'GIT_TERMINAL_PROMPT':'0','GIT_AUTHOR_NAME':'NFC','GIT_COMMITTER_NAME':'NFC',
             'GIT_AUTHOR_EMAIL':'audit@example.invalid','GIT_COMMITTER_EMAIL':'audit@example.invalid',
             'GIT_AUTHOR_DATE':'2025-01-01T10:00:00Z','GIT_COMMITTER_DATE':'2025-01-01T10:00:00Z'})
    out=p.stdout.decode().replace(str(scratch),'<TMP>')
    raw['git_witness'].append([list(args),p.returncode,out,p.stderr.decode().replace(str(scratch),'<TMP>')])
    assert p.returncode in rc, args
    return out.strip()
def plan(n=1,paths=None,obl=None,delay=False,ask=''):
    p={'title':'Décalage','intent':'Ajouter au nombre donné','question':ask,'profile':'python','entry':'shift.py',
        'obligations':obl if obl is not None else ['Avec 0 rendre '+str(n)],'work':[{'name':'sum','paths':paths or ['shift.py'],
        'dependencies':[],'objective':'Calculer'}],'probes':[{'name':'zero','steps':[{'args':['0'],'exit':0,'stdinHex':'',
        'stdoutHex':(str(n)+'\n').encode().hex(),'stderrHex':''}]}]}
    content=('import time; time.sleep(0.35)\n' if delay else '')+f'import sys\nprint(int(sys.argv[1])+{n})\n'
    return {'plan-0':p,'code-sum':{'files':[{'path':'shift.py','content':content}]}}
def replay(label,p):
    (scratch/label).write_text(json.dumps(p))
    raw['fixtures'][label]=p
    return '--replay:/work/'+label
def args(project,cmd,fixture,base=None,prompt='Ajouter 1 à un argument entier et écrire le résultat suivi de LF.'):
    return ['build','--profile:python','--command:'+cmd,'--project:'+project,'--prompt:'+prompt,fixture]+(['--import:/work/'+base] if base else [])
def exe(name,dest,n):
    # Le programme ne voit ni la définition de l'oracle ni les états des autres essais.
    series=[]
    for i in [3,-19,42]:
        p=subprocess.run(bt()+['--ro-bind',str(dest),'/app','--chdir','/tmp','--','/app/bin/app',str(i)],
             env=clean,capture_output=True,timeout=7)
        expected=(str(n+i)+'\n').encode()
        series.append({'arg':i,'exit':p.returncode,'out':p.stdout.hex(),'err':p.stderr.hex(),'expected':expected.hex(),
            'ok':(p.returncode,p.stdout,p.stderr)==(0,expected,b'')})
    raw['oracles'][name]=series
    return all(x['ok'] for x in series)
def exported(name,j):
    dst=scratch/name
    cli(name,'export','--run:'+j['run'],'--dest:/work/'+name)
    return dst
def check(name,condition):
    raw['assertions'][name]=bool(condition)
def arch(j):
    return scratch/'control'/'runs'/j['run']/'published'/'app.tar.gz'
def states():
    with sqlite3.connect(scratch/'control'/'control.sqlite') as conn:
        return conn.execute('select project,command,state,parent_release,id from runs order by rowid').fetchall()
def scenario():
    # Qualification de l'oracle comportemental avant son application à une livraison.
    for n,label in [(1,'V00_good'),(2,'V00_mutant')]:
        dest=scratch/label
        (dest/'bin').mkdir(parents=True)
        app=dest/'bin/app'
        app.write_text('#!/usr/bin/python3\nimport sys\nprint(int(sys.argv[1])+'+str(n)+')\n')
        app.chmod(0o755)
        assert exe(label,dest,1)==(n==1)
    raw['oracle_calibrated']=True
    g.mkdir()
    git('init','-q','-b','originLocal')
    (g/'shift.py').write_text('pass\n')
    (g/'notes.txt').write_text('base\n')
    git('add','.')
    git('commit','-qm','base')
    head=git('rev-parse','HEAD')
    git('init','--bare','-q','../sink.git')
    git('remote','add','local','../sink.git')
    git('push','-q','local','originLocal')
    git('worktree','add','-qb','variation','../variation','HEAD')
    (g/'notes.txt').write_text('édition non commise\n')
    (g/'nouveau.txt').write_text('inédit\n')
    before=git('status','--porcelain')
    snap={p.name:sha(p) for p in g.iterdir() if p.is_file()}
    r1=replay('initial.json',plan())
    r2=replay('amend.json',plan(2))
    cli('V01','init','--limit:0')
    first=args('version','first',r1,'depot')
    one=cli('V02',*first)
    assert one['status']=='done', one
    initial=sha(arch(one))
    two=cli('V03',*first)
    check('V03_identical_import_returns_receipt',two.get('receipt')==one['receipt'])
    ex=exported('V04',one)
    check('V04_export_behavior',exe('V04',ex,1))
    check('V04_git_dirty_preserved',all((ex/'source'/k).is_file() and sha(ex/'source'/k)==v for k,v in snap.items() if k!='shift.py'))
    check('V04_git_metadata_excluded',not (ex/'source/.git').exists())
    check('V04_input_untouched',git('status','--porcelain')==before and git('rev-parse','HEAD')==head and snap=={p.name:sha(p) for p in g.iterdir() if p.is_file()})
    cli('V05','export','--run:'+one['run'],'--dest:/work/V04')
    check('V05_no_overwrite',raw['cli']['V05']['returncode']!=0 and exe('V05',ex,1))
    am=cli('V06','amend','--run:'+one['run'],'--prompt:Ajouter 2 au lieu de 1.','--command:next',r2)
    check('V06_amend',am['status']=='done' and exe('V06',exported('V06export',am),2))
    check('V07_old_preserved',sha(arch(one))==initial and exe('V07',exported('V07export',one),1))
    stale=cli('V08','amend','--run:'+one['run'],'--prompt:Ajouter 2.','--command:obsolete',r2)
    check('V08_stale_refused',stale.get('status')=='blocked' and arch(stale).exists())
    old=arch(one).read_bytes()
    arch(one).write_bytes(old+b'changed')
    no=exported('V09',one)
    check('V09_tamper_refused',not no.exists() and raw['cli']['V09']['returncode']!=0)
    arch(one).write_bytes(old)
    # La nouvelle mission peut utiliser une livraison exportée comme dossier ordinaire.
    noGit=cli('V10',*args('nogit','plain',r1,'V04/source'))
    check('V10_nogit',noGit.get('status')=='done')
    # Concurrence à parent commun, nouvelle racine, pas d'inférence.
    slow=replay('slow.json',plan(delay=True))
    with cf.ThreadPoolExecutor(4) as executor:
        for i,projects in enumerate([['shared']*4,['a','b','c','d'],['idem']*4]):
            labels=['V1'+str(i+1)+'_'+str(k) for k in range(4)]
            tasks=[executor.submit(cli,label,*args(proj,str(k) if i!=2 else 'same',slow)) for k,(proj,label) in enumerate(zip(projects,labels))]
            for t in tasks:t.result()
            subset=[r for r in states() if r[0] in projects]
            raw['V1'+str(i+1)+'_states']=subset
            if i==0:check('V11_single_promotion_same_parent',len(subset)==4 and len(set(r[3] for r in subset))==1 and sum(r[2]=='done' for r in subset)==1)
            if i==1:check('V12_distinct_projects',len(subset)==4 and all(r[2]=='done' for r in subset))
            if i==2:check('V13_one_run_duplicate',len(subset)==1 and subset[0][2]=='done')
    # Équivalence sémantique du plan fourni et rejeu d’une commande.
    workflow=plan()['plan-0']
    file=scratch/'flow.json'
    file.write_text(json.dumps(workflow))
    a=args('structure','order',r1)+['--workflow:/work/flow.json']
    first=cli('V14a',*a)
    file.write_text(json.dumps(workflow,sort_keys=True))
    second=cli('V14b',*a)
    check('V14_semantic_identity',first.get('status')=='done' and first.get('receipt')==second.get('receipt'))
    # Mutations isolées. Les exigences de livrable restent explicites dans la demande.
    for scenarioName,p in [('V15',plan(paths=['shift.py','guide.txt'],obl=['Livrer guide.txt et shift.py'])),
                           ('V16',plan(obl=['']))]:
        q='Ajouter 1 à un argument et livrer shift.py et guide.txt.' if scenarioName=='V15' else 'Ajouter 1 à un argument.'
        result=cli(scenarioName,*args('bad'+scenarioName,'check',replay(scenarioName+'.json',p),prompt=q))
        if scenarioName=='V15':
            output=exported('V15export',result) if result.get('status')=='done' else None
            raw['V15_files']=sorted(str(p.relative_to(output)) for p in output.rglob('*') if p.is_file()) if output else []
            check('V15_enforce_named_artifact',result.get('status')!='done' or 'source/guide.txt' in raw['V15_files'])
        else:check('V16_empty_obligation_rejected','plan' not in result)
    # Question puis réponse, obligation préexistante à maintenir.
    asked=cli('V17a',*args('dialogue','ask',replay('ask.json',plan(ask='Quel décalage ?')),prompt='Décaler mon entier.'))
    answer=cli('V17b','amend','--run:'+asked['run'],'--command:reply','--prompt:Un de plus.',r1)
    check('V17_clarification',asked.get('status')=='needs_input' and answer.get('status')=='done' and exe('V17',exported('V17export',answer),1))
    # Soumission répétée sans dossier importé et conflit explicite.
    re=args('repeat','same',r1)
    j=cli('V18a',*re)
    k=cli('V18b',*re)
    check('V18_repeat_no_import',j.get('status')=='done' and j.get('receipt')==k.get('receipt'))
    cli('V18c',*args('repeat','same',r1,prompt='Autre objectif'))
    check('V18_changed_refused',raw['cli']['V18c']['returncode']==2)
    # La réponse devient la base de travail sans toucher le dépôt d'origine.
    nextOne=cli('V19',*args('version','last',r1))
    check('V19_new_mission_preserves_notes',nextOne.get('status')=='done' and sha(arch(nextOne).parent/'source/notes.txt')==snap['notes.txt'])
    git('diff','--','notes.txt')
    variation=scratch/'variation'
    (variation/'notes.txt').write_text('changement B\n')
    git('commit','-qam','B',repo=variation)
    git('add','notes.txt')
    git('commit','-qm','A')
    git('merge-tree','--write-tree','HEAD','variation',rc=(1,))
    git('revert','--no-edit','HEAD')
    git('log','--format=%s')
    raw['db_final']=states()
    cli('V20','budget')
    with sqlite3.connect(scratch/'control/control.sqlite') as conn:
        raw['db_integrity']=conn.execute('pragma integrity_check').fetchall()
        raw['db_foreign_keys']=conn.execute('pragma foreign_key_check').fetchall()
    check('V20_final',raw['db_integrity']==[('ok',)] and not raw['db_foreign_keys'] and raw['cli']['V20']['response']['sends']==0)
with tempfile.TemporaryDirectory(prefix='nfc-ver-') as tmp:
    scratch=Path(tmp)
    g=scratch/'depot'
    try: scenario()
    finally:
        opt.out.write_text(json.dumps(raw,indent=2,sort_keys=True,ensure_ascii=False).replace(str(scratch),'<TMP>')+'\n')
        print(raw['assertions'])
