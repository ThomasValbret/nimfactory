"""L-gtk | GTK4, Xvfb et AT-SPI. À lancer par studio.sh gtk."""
import sys, subprocess as sub, os, time, json, tempfile, shutil
from pathlib import Path
import gi
gi.require_version("Atspi","2.0")
from gi.repository import Atspi as A
from Xlib import X, XK, display
from Xlib.ext import xtest
from PIL import ImageGrab
ROOT = Path(__file__).resolve().parents[1]
bin_dir = Path(sys.argv[1]).resolve() / 'build'
T = Path(tempfile.mkdtemp(prefix="gui-"))
os.chdir(T)
os.environ['NF2_ROOT']=str(T/"state")
plan={"title":"Plus sept","intent":"Ajouter 7","question":"","profile":"python","entry":"app.py","obligations":["Additionner sept à un entier"],
      "work":[{"name":"lib","paths":["util.py"],"dependencies":[],"objective":"Additionner"},
              {"name":"client","paths":["app.py"],"dependencies":[],"objective":"Lire un entier"}],
      "probes":[{"name":"zero","steps":[{"args":["0"],"stdinText":"","stdinHex":"","stdoutText":"7\n","stderrText":"","exit":0}]}]}
replay={"plan-0":plan, "code-lib":{"files":[{"path":"util.py","content":"def add(x):\n    return x + 7\n"}]},
        "code-client":{"files":[{"path":"app.py","content":"import sys\nfrom util import add\nprint(add(int(sys.argv[1])))\n"}]}}
Path("replay.json").write_text(json.dumps(replay))
logs={"sha":"c61d726e381c71d4dfe236f7a147155abde94ab5","case":"L-gtk","events":[]}
def note(event,value):
    print(event,str(value)[:350],flush=True)
    logs["events"].append([event,value])
    (ROOT/"results/studio_gtk.json").write_text(json.dumps(logs,ensure_ascii=False,indent=2))
def nf(*args):
    p=sub.run([bin_dir/'nf',*args,'--root:'+str(T/'state')],capture_output=True,timeout=60)
    if p.stderr: print(p.stderr.decode()[-800:])
    return json.loads(p.stdout)
def build(name):
    result=nf('build','--project:'+name,'--prompt:Add seven','--replay:replay.json','--budget:0')
    note('fixture '+name,result['status'])
    assert result['status']=='done',result
    return result['run']
def elements(a):
    if not a: return
    yield a
    for i in range(a.get_child_count()):
        yield from elements(a.get_child_at_index(i))
def nodes(role=None,name=None):
    return [w for w in elements(A.get_desktop(0)) if (role is None or w.get_role_name()==role) and (name is None or w.get_name()==name)]
def execute_export(folder,argument):
    return sub.run(['bwrap','--unshare-all','--die-with-parent','--cap-drop','ALL','--dev','/dev','--proc','/proc',
        '--ro-bind','/usr','/usr','--ro-bind','/bin','/bin','--ro-bind','/lib','/lib','--ro-bind','/lib64','/lib64',
        '--ro-bind',str(T/folder),'/pkg','--tmpfs','/tmp','--chdir','/tmp','--','/pkg/bin/app',str(argument)],
        capture_output=True,timeout=5,env={'PATH':'/usr/bin:/bin','LANG':'C.UTF-8','HOME':'/tmp'})
def wait(f,timeout=8):
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        if f(): return
        time.sleep(.15)
    raise RuntimeError('timeout')
def openstudio():
    global p
    p=sub.Popen([bin_dir/'nfstudio'],stdout=sub.DEVNULL,stderr=open('gtk.log','a'))
    wait(lambda:nodes(name="Construire"))
    time.sleep(.9)
def close():
    p.terminate()
    p.wait(timeout=5)
    time.sleep(.4)
def shot(name):
    time.sleep(.25)
    ImageGrab.grab(xdisplay=os.environ['DISPLAY']).crop((0,0,1160,780)).save(ROOT/'evidence/screenshots'/('gtk-'+name+'.png'))
def mouse(w):
    r=w.get_extents(A.CoordType.WINDOW)
    assert r.width>0 and r.height>0
    xtest.fake_input(d,X.MotionNotify,x=r.x+r.width//2,y=r.y+r.height//2)
    for k in [X.ButtonPress,X.ButtonRelease]: xtest.fake_input(d,k,1)
    d.sync()
    time.sleep(.18)
def press(*keys):
    for k in keys:
        v=d.keysym_to_keycode(XK.string_to_keysym(k))
        for t in [X.KeyPress,X.KeyRelease]: xtest.fake_input(d,t,v)
    d.sync()
    time.sleep(.2)
def run():
    global d
    d=display.Display()
    a=build('alpha')
    b=build('beta')
    openstudio()
    def click(name): mouse(nodes(name=name)[0])
    def text(idx): return A.Text.get_text(nodes('text')[idx],0,-1)
    def fill(idx,value):
        w=nodes('text')[idx]
        assert w.set_text_contents(value)
        time.sleep(.04)
        assert text(idx)==value,(text(idx),value)
    def status(): return nodes('label')[-1].get_name()
    note("initial", [status(),[text(i)[:40] for i in range(len(nodes('text')))]])
    click('Construire')
    note('empty submit',status())
    fill(4,'app.py')
    click('Ouvrir')
    note('code',text(5))
    shot('code')
    fill(5,text(5)+"# test-draft\n")
    click('Enregistrer le brouillon')
    note('draft',[status(),Path(text(2),'app.py').read_text(),Path('state/runs',b,'published','source','app.py').read_text()])
    click("Workflow")
    note('workflow',[text(i) for i in range(len(nodes('text')))])
    fill(5,"lib")
    fill(6,"client")
    click('Ajouter le lien')
    note('connect',status())
    shot('graph')
    click("Plan éditable")
    note('plan',text(5))
    connected=text(5)
    shot("plan")
    click('Workflow')
    fill(5,"client")
    fill(6,"lib")
    click('Ajouter le lien')
    note('cycle',status())
    fill(5,"lib")
    fill(6,"client")
    click('Retirer le lien')
    note('disconnect',status())
    click("Plan éditable")
    note("disconnected",json.loads(text(5))["work"][1]["dependencies"])
    click('Reçus et diagnostics')
    note("events",text(5)[:480])
    shot("receipts")
    click('Code')
    fill(-1,str(T/'export'))
    click('Exporter')
    wait(lambda:Path('export/bin/app').is_file())
    check=execute_export('export',-21)
    note('export',[check.returncode,check.stdout.decode(),check.stderr.decode()])
    assert check.stdout==b'-14\n' and check.returncode==0
    time.sleep(.7)
    click('Exporter')
    time.sleep(.7)
    note('export twice',[status(),execute_export('export',11).stdout.decode()])
    fill(1,'Add seven again')
    fill(3,'0')
    click('Amender la mission')
    time.sleep(2)
    note("amend",[status(),nf('list')])
    mouse(nodes('combo box')[0])
    press('Down','Down','Return')
    time.sleep(.45)
    note("switch project",[status(),text(0),text(2),text(5)])
    shot("switch")
    click('Enregistrer le brouillon')
    note("save after switch",status())
    click("Plan éditable")
    fill(5,'{"note":"unsaved"}')
    click("Code")
    click("Construire")
    time.sleep(1.3)
    import sqlite3
    with sqlite3.connect("file:state/control.sqlite?mode=ro",uri=True) as db:
        pr,jsonReq,st=db.execute('SELECT project,request,state FROM runs ORDER BY rowid DESC LIMIT 1').fetchone()
        note("build after switch",[pr,json.loads(jsonReq)['base'],st])
    click('Plan éditable')
    note('unsaved draft after build',text(5)[:70])
    click("Code")
    fill(0,'gamma')
    click('Plan éditable')
    fill(5,'{}')
    click('Exécuter le plan')
    note("invalid plan",status())
    fill(5,connected)
    click('Exécuter le plan')
    time.sleep(1.3)
    last=nf('list')['runs'][0]
    note('workflow result', [last,status(),nf("inspect","--run:"+last["run"])["events"]])
    click("Reprendre")
    time.sleep(1.0)
    note("resume blocked",nf("inspect","--run:"+last["run"])["events"][-3:])
    close()
    openstudio()
    note("reopen",[status(),text(0),text(2),text(5)])
    click('Plan éditable')
    note('reopened graph',json.loads(text(5))==json.loads(connected))
    target=next(w for w in d.screen().root.query_tree().children if w.get_geometry().width==1160)
    target.configure(width=900,height=560)
    d.sync()
    time.sleep(.5)
    size=target.get_geometry()
    note("resize",[size.width,size.height,nodes(name="Exécuter le plan")[0].get_extents(A.CoordType.WINDOW).x])
    shot("small")
    path=next(Path('state/workflows').glob('*.json'))
    assert json.loads(path.read_text())==json.loads(connected)
    ctrl=nf('build','--project:control','--prompt:Add seven','--replay:replay.json','--budget:0','--workflow:'+str(path))
    note('CLI control with GUI workflow and replay',[ctrl['status'],ctrl['plan']['work']])
    nf('export','--run:'+ctrl['run'],'--dest:ctrl')
    check=execute_export('ctrl',35)
    note('CLI workflow result',[check.returncode,check.stdout.decode()])
    assert check.stdout==b'42\n' and check.returncode==0

    close()
    needs={"plan-0":dict(replay['plan-0'],question="Quel décalage ?",work=[],probes=[])}
    Path('query.json').write_text(json.dumps(needs))
    request=nf('build','--project:question','--prompt:Ajouter une valeur','--budget:0','--replay:query.json')
    note('ask',[request['status'],request['events'][-1]])
    openstudio()
    note("question displayed",status())
    fill(1,'7')
    fill(3,'0')
    click('Amender la mission')
    time.sleep(1.0)
    with sqlite3.connect("file:state/control.sqlite?mode=ro",uri=True) as db:
        pr,jsonReq,st=db.execute('SELECT project,request,state FROM runs ORDER BY rowid DESC LIMIT 1').fetchone()
        note('answer',[pr,json.loads(jsonReq)['prompt'],st])
    close()
    replay["code-client"]["files"][0]["content"]="import time\ntime.sleep(3)\n"+replay["code-client"]["files"][0]["content"]
    Path("slow.json").write_text(json.dumps(replay))
    slow=sub.Popen([bin_dir/'nf','build','--project:slow','--prompt:Add seven','--replay:slow.json','--budget:0'],stdout=sub.DEVNULL)
    try:
        wait(lambda:nf('list')['runs'][0]['project']=='slow')
        r=nf('list')['runs'][0]['run']
        openstudio()
        note("pause before", status())
        click('Pause')
        note("pause after",status())
        slow.wait(timeout=20)
        time.sleep(.6)
        note('pause reached',[status(),nf('inspect','--run:'+r)['status']])
        click('Reprendre')
        time.sleep(.45)
        note('resume running',status())
        click('Annuler')
        time.sleep(4.0)
        note('cancelled',[status(),nf('inspect','--run:'+r)['events'][-9:]])
    finally:
        if slow.poll() is None: slow.terminate()

try: run()
finally:
    if 'p' in globals() and p.poll() is None: close()
    shutil.rmtree(T)
