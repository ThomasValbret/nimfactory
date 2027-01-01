"""L-web. Chromium sans privilèges, profil neuf. Espace réseau loopback uniquement."""
import json, os, subprocess as sub, sys, tempfile, time, urllib.request, shutil
from pathlib import Path
from playwright.sync_api import sync_playwright
ROOT = Path(__file__).resolve().parents[1]
T=Path(tempfile.mkdtemp(prefix='browser-'))
os.chdir(T)
os.environ['TMPDIR']=str(T)
url='http://127.0.0.1:18885'
focus='questions' in sys.argv
logs={"sha":"10a1b48c9404950ad531e198e226d9785a709b24","case":"L-web","events":[]}
def note(name,value):
    print(name,str(value)[:340],flush=True)
    logs["events"].append([name,value])
    (ROOT/('results/studio_questions.json' if focus else 'results/studio_web.json')).write_text(json.dumps(logs,ensure_ascii=False,indent=2))
def get(endpoint):
    with urllib.request.urlopen(url+'/api/'+endpoint,timeout=4) as r:
        return json.load(r)
def snap(pid='alpha'):
    return get('snapshot?project_id='+pid)
def summary(name,pid='alpha'):
    s=snap(pid)
    note(name,{**{k:s.get(k) for k in ['project_id','current_plan_version','last_verdict','next_action','capabilities','paused','aborted','objective']},
     'draft':{k:s.get('workflow_draft',{}).get(k) for k in ['validation_ok','validation_errors','draft_revision','published']},
     'steps':[[v.get(k) for k in ['id','title','status']] for v in s.get('steps',[])]})
def shot(name):
    page.screenshot(path=ROOT/'evidence/screenshots'/('web-'+name+'.png'))
def action(k,extra=''):
    return page.locator('[data-action="'+k+'"]'+extra).first
def click(k,extra=''):
    target=action(k,extra)
    try: target.click(timeout=850)
    except Exception as e:
        note("keyboard fallback "+k+extra, str(e)[:470])
        target.press("Enter")
def mode(name):
    click('mode',f'[data-mode="{name}"]')
def field(sel,value):
    page.locator('#'+sel).fill(value)
def command(k):
    with page.expect_request(lambda r:r.method=='POST' and r.url.endswith('/api/command')) as req:
        click(k)
    env=req.value.post_data_json
    for i in range(90):
        page.wait_for_timeout(175)
        try:
            r=get('command?id='+env['command_id']+'&project_id='+env['project_id'])
        except urllib.error.HTTPError as e:
            if e.code==404: continue
            raise
        if r.get('status')=='done': break
    note("command "+k, {key:r.get(key) for key in ['command','command_id','status','ok','verdict','message','provider_calls_this_command','api_calls_this_command']})
    page.wait_for_timeout(1300)
def connect(src,dst):
    click('composer_out',f'[data-node="{src}-1"]')
    click('composer_in',f'[data-node="{dst}-1"]')
def run(pw):
    global page
    browser=pw.chromium.launch(executable_path='/usr/bin/chromium',chromium_sandbox=True,
        args=['--disable-background-networking','--disable-gpu','--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1'])
    note("chromium",browser.version)
    page=browser.new_page(viewport={'width':1580,'height':1000})
    page.set_default_timeout(5500)
    page.on("pageerror",lambda e:note("javascript error",e.stack[:850]))
    csp=[]
    page.on('console',lambda msg:csp.append(msg.text[:240]) if 'Content Security Policy' in msg.text and len(csp)<3 else None)
    note('csp header',page.goto(url).headers['content-security-policy'])
    page.wait_for_timeout(850)
    note("initial",page.locator('body').inner_text()[:1000])
    if focus:
        framing(page)
        browser.close()
        return
    mode('Nouveau')
    field('new-proj-id','alpha')
    field('ask-objective','Ajouter sept à un entier fourni en argument dans app.py et afficher le résultat sur une ligne.')
    command("create_workflow")
    summary('created')
    mode("Compositeur")
    for kind in ['prep','coder','verify','decision','coder']:
        click('composer_add',f'[data-kind="{kind}"]')
    note('add',page.locator('.composer-node').count())
    click('composer_remove')
    note('remove',page.locator('.composer-node').count())
    note("positions",page.locator(".composer-node").evaluate_all("n=>n.map(e=>[e.dataset.node,e.getAttribute('style')])"))
    shot("nodes")
    note("geometry",page.locator(".composer-node").evaluate_all("n=>n.map(e=>[e.dataset.node,e.offsetLeft,e.offsetTop])"))
    note("csp console",csp)
    click('select_project','[data-project="start"]')
    note('dirty guard',page.locator('body').inner_text()[:460])
    connect('prep','coder')
    connect('coder','verify')
    connect('verify','decision')
    connect('decision','prep')
    note('connected',page.locator('.composer-wire').count())
    command('save_workflow_draft')
    summary("cycle")
    shot("cycle")
    click('composer_select','[data-node="prep-1"]')
    click('composer_unlink')
    note('unlink',page.locator('.composer-wire').count())
    click('composer_select','[data-node="coder-1"]')
    field('composer-title','Ajouter sept')
    field('composer-goal','Écrire app.py qui additionne sept.')
    click('composer_apply')
    note('title',page.locator('.composer-node.coder').inner_text())
    def pos(): return page.locator('.composer-node.coder').get_attribute('style')
    before=pos()
    action('composer_nudge','[data-dir="right"]').press('Enter')
    after=pos()
    grip=page.locator('.composer-node.coder .composer-grip')
    grip.scroll_into_view_if_needed()
    box=grip.bounding_box()
    x,y=box['x']+8,box['y']+7
    page.mouse.move(x,y)
    page.mouse.down()
    page.mouse.move(x+47,y+35,steps=6)
    page.mouse.up()
    drag=pos()
    click("composer_autolayout")
    note("move keyboard drag layout",[before,after,drag,pos()])
    command('save_workflow_draft')
    summary("dag")
    shot("composer")
    other=browser.new_page(viewport={'width':1580,'height':1000})
    other.goto(url)
    other.locator('[data-action="select_project"][data-project="alpha"]').click(timeout=5000)
    other.wait_for_timeout(650)
    other.locator('[data-mode="Compositeur"]').click()
    note("second client", [other.locator(".composer-node").count(),other.locator('.composer-state').first.inner_text()])
    click("reload_workflow_draft")
    note("reload",[page.locator(".composer-node").count(),page.locator(".composer-state").first.inner_text()])
    command('publish_workflow_draft')
    summary("published")
    mode('Nouveau')
    note('after publication',page.locator('body').inner_text()[:1200])
    command('ask')
    summary("ask")
    mode('Workflows')
    shot("run")
    if action('pause_after_step').count():
        command("pause_after_step")
        summary('pause')
        if action('resume').count():
            command('resume')
            summary('resume')
    elif action('run').count():
        command("run")
        summary("running")
    note('timeline',page.locator('body').inner_text()[:1800])
    shot("progress")
    mode('IDE')
    page.wait_for_timeout(600)
    note('IDE',page.locator('body').inner_text()[:800])
    if action('ide_open','[data-path="app.py"]').count():
        click('ide_open','[data-path="app.py"]')
        page.wait_for_timeout(500)
        note('open',[page.locator('#ide-content').input_value(),page.locator('#ide-content').get_attribute('readonly'),page.locator('#ide-highlight span').count()])
        click('ide_open','[data-path="lib.py"]')
        page.wait_for_timeout(500)
        note('tabs',page.locator('.ide-open-tab').count())
        click('ide_panel','[data-panel="search"]')
        field('ide-search','add')
        click('ide_search')
        page.wait_for_timeout(500)
        note('hits',page.locator('.ide-hit').all_text_contents())
        if action('ide_hit').count():
            click('ide_hit')
            page.wait_for_timeout(500)
            note('jump',page.locator('#ide-content').input_value())
    shot('ide')
    for panel in ['journal','diagnostics','diff']:
        click('ide_panel',f'[data-panel="{panel}"]')
        note(panel,page.locator('#app').inner_text()[-430:])
    click('ide_zone','[data-zone="candidate"]')
    page.wait_for_timeout(700)
    note('candidate',page.locator('#app').inner_text()[:520])
    mode('Fournisseurs')
    page.wait_for_timeout(700)
    note('providers',page.locator('#app').inner_text()[:670])
    shot('providers')
    mode('Workflows')
    if action('abort').count():
        command('abort')
        summary('abort')
    other.close()
    deterministic(page)
    framing(page)
    browser.close()
def deterministic(page):
    mode('Nouveau')
    field('new-proj-id','beta')
    field('ask-objective','Vérifier que le fichier app.py existe dans la source.')
    command("create_workflow")
    mode("Compositeur")
    for kind in ['verify','decision']:
        click('composer_add',f'[data-kind="{kind}"]')
    connect('verify','decision')
    click('composer_select','[data-node="verify-1"]')
    field('composer-config',json.dumps({'mandate':{'constraints':['file_exists:app.py']}}))
    click('composer_apply')
    command('save_workflow_draft')
    summary("beta dag","beta")
    command('publish_workflow_draft')
    mode('Nouveau')
    command('ask')
    summary('beta plan','beta')
    mode("Workflows")
    command('run')
    summary('beta run','beta')
    note('beta snapshot', {k:snap('beta').get(k) for k in ['steps','blocked_reason','workspace','qualified_execution']})
    shot('beta')
    base=Path(snap('beta')['workspace']['candidate_ref'])
    note("beta oracle",[bool((s/'app.py').is_file()),(base/'app.py').read_text()])
    mode("IDE")
    click('ide_zone','[data-zone="candidate"]')
    page.wait_for_timeout(600)
    if action('ide_open','[data-path="app.py"]').count():
        click('ide_open','[data-path="app.py"]')
        page.wait_for_timeout(500)
        editor=page.locator('#ide-content')
        note('beta edit',[editor.input_value(),editor.get_attribute('readonly')])
        if editor.get_attribute('readonly') is None:
            editor.fill(editor.input_value()+'# saved beta\n')
            editor.press('Control+s')
            page.wait_for_timeout(1500)
            note('beta saved',[page.locator('#app').inner_text()[:620],snap('beta')['workspace']])
            click('ide_open','[data-path="app.py"]')
            page.wait_for_timeout(550)
            new=Path(snap('beta')['workspace']['candidate_ref'])
            note("beta diff",[editor.input_value(),(new/'app.py').read_text(),(base/'app.py').read_text(),(s/'app.py').read_text()])
            shot('saved')

def framing(page):
    mode('Nouveau')
    field('new-proj-id','gamma')
    field('ask-objective','Présenter le fichier choisi avec le format choisi.')
    command("create_workflow")
    mode("Compositeur")
    def draft(nodes):
        return json.dumps(dict(schema="nimfactory.workflow-draft/0.1",objective="Présenter le fichier",base_plan_version=0,composer_layout={},nodes=nodes))
    def node(i): return dict(id=str(i),kind="prep",title="Ligne "+str(i),depends_on=[])
    click('composer_expert')
    field('workflow-draft',draft([node(i) for i in range(128)]))
    start=time.monotonic()
    click('composer_expert')
    note("128 nodes",[page.locator('.composer-node').count(),page.locator(".composer-node").evaluate_all("n=>new Set(n.map(e=>e.offsetLeft+','+e.offsetTop)).size"),round(1000*(time.monotonic()-start))])
    click('composer_expert')
    field('workflow-draft',draft([node(i) for i in range(129)]))
    click('composer_expert')
    note("129 nodes",page.locator('#app').inner_text()[:290])
    g=[dict(id="read",kind="prep",title="Choisir le fichier",depends_on=[],framing_questions=["Quel fichier ?","Quel format ?"],evidence_ports=[dict(name="value",schema="text/plain",required=True)]),
       dict(id="decide",kind="decision",title="Clore",depends_on=["read"],dependency_ports=[dict(name="value",schema="image/png",required=True)])]
    note('gamma draft',g)
    field('workflow-draft',draft(g))
    command('save_workflow_draft')
    summary("gamma dag","gamma")
    if action('publish_workflow_draft').is_enabled():
        command('publish_workflow_draft')
        mode('Nouveau')
        command('ask')
        if focus:
            note('before switch',page.locator('#app').inner_text()[:620])
            mode('Workflows')
            page.wait_for_timeout(950)
            note('after switch',page.locator('#app').inner_text()[:960])
            shot('cadrage')
        for answer in ["app.py","text/plain"]:
            note('questions',[snap('gamma').get('framing_questions'),snap('gamma').get('last_verdict')])
            if not (page.locator('#framing-answer').count() and action('clarify_framing').count()): break
            field('framing-answer',answer)
            command('clarify_framing')
        summary('gamma questions','gamma')
        note('gamma final',[snap('gamma').get('framing_questions'),snap('gamma').get('qualified_execution')])
        shot('answered' if focus else 'questions')

s=(T/'source')
s.mkdir()
(s/'app.py').write_text('from lib import add\nprint(add(4))\n')
(s/'lib.py').write_text('def add(x):\n    return x + 3\n')
art=T/'artefacts'
art.mkdir()
proc=sub.Popen([ROOT/'build/nimfactory-studio','--store',T/'state.db','--project-id','start','--cwd',s,
      '--port','18885','--route','api','--artifact-dir',art],stdout=sub.DEVNULL,stderr=open('server.log','w'))
try:
    with sync_playwright() as pw:
        run(pw)
finally:
    proc.terminate()
    proc.wait(3)
    print(Path('server.log').read_text()[-500:])
    shutil.rmtree(T)
