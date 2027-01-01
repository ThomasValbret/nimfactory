"""L-product / D5 / F — Rejeu de deux sources, oracle externe sur le paquet exporté."""
import sys, subprocess as sub, os, time, json, tempfile, shutil, hashlib
from pathlib import Path
import gi
gi.require_version("Atspi","2.0")
from gi.repository import Atspi as A
from Xlib import X, XK, display
from Xlib.ext import xtest
from PIL import ImageGrab
ROOT = Path(__file__).resolve().parents[1]
bin_dir = Path(sys.argv[1]).resolve() / 'build'
T = Path(tempfile.mkdtemp(prefix="uicheck-"))
os.chdir(T)
log={"sha":"c61d726e381c71d4dfe236f7a147155abde94ab5","case":"L-product","configuration":"desktop, replay, budget 0","trials":[]}
def save():
    (ROOT/"results/studio_product.json").write_text(json.dumps(log,indent=2,ensure_ascii=False))
def elements(a):
    if not a: return
    yield a
    for i in range(a.get_child_count()):
        yield from elements(a.get_child_at_index(i))
def nodes(role=None,name=None):
    return [w for w in elements(A.get_desktop(0)) if (role is None or w.get_role_name()==role) and (name is None or w.get_name()==name)]
def wait(f):
    end=time.monotonic()+7
    while time.monotonic()<end:
        if f(): return
        time.sleep(.15)
    raise RuntimeError('timeout')
def mouse(w):
    r=w.get_extents(A.CoordType.WINDOW)
    assert r.width>0 and r.height>0
    xtest.fake_input(d,X.MotionNotify,x=r.x+r.width//2,y=r.y+r.height//2)
    for k in [X.ButtonPress,X.ButtonRelease]: xtest.fake_input(d,k,1)
    d.sync()
    time.sleep(.25)
def nf(*args):
    p=sub.run([bin_dir/'nf',*args,'--root:'+str(T/'state')],capture_output=True,timeout=100)
    if p.stderr: print(p.stderr.decode()[-800:])
    return json.loads(p.stdout)
def trial(name,source):
    brief="GTK4. Entrer un entier, cliquer sur Add pour l'ajouter au compteur et afficher Count N. Mémoriser au redémarrage. --report donne le total, --nf-smoke affiche NF_UI_READY après démarrage."
    plan={"title":"Counter","intent":brief,"entry":"counter.nim","profile":"desktop","question":"",
          "obligations":["Addition via bouton Add","Persistance","Rapport CLI"],
          "work":[{"name":"ui","objective":brief,"paths":["counter.nim"],"dependencies":[]}],
          "probes":[{"name":"report","steps":[{"args":["--report"],"stdinText":"","stdinHex":"","stdoutText":"0\n","stderrText":"","exit":0}]}]}
    replay={"plan-0":plan,"code-ui":{"files":[{"path":"counter.nim","content":source}]}}
    Path("replay.json").write_text(json.dumps(replay))
    before=time.monotonic()
    report=nf("build","--project:"+name,"--prompt:"+brief,"--replay:replay.json","--budget:0")
    item={"name":name,"source_sha256":hashlib.sha256(source.encode()).hexdigest(),"status":report['status'],"engine":report,"build_seconds":round(time.monotonic()-before,3)}
    log['trials'].append(item)
    save()
    print(name,report['status'],report['events'][-1],flush=True)
    if report['status']!="done": return
    nf('export','--run:'+report['run'],'--dest:'+name)
    app=T/name/'bin/app'
    item['export_sha256']=hashlib.sha256(app.read_bytes()).hexdigest()
    data=T/(name+'_data')
    data.mkdir()
    env=dict(os.environ,NF_DATA_DIR=str(data))
    # La fenêtre et l'AT-SPI passent par les sockets du seul serveur Xvfb de cet essai.
    cmd=['bwrap','--unshare-pid','--die-with-parent','--cap-drop','ALL','--dev','/dev','--proc','/proc','--tmpfs','/tmp']
    for path in ['/usr','/lib','/lib64','/bin','/etc/fonts','/etc/alternatives','/etc/ld.so.cache','/tmp/.X11-unix',env['XAUTHORITY'],env['XDG_RUNTIME_DIR'],str(T/name)]:
        cmd+=['--ro-bind',path,path]
    address=env['DBUS_SESSION_BUS_ADDRESS']
    if address.startswith('unix:path='):
        path=address.split('=',1)[1].split(',')[0]
        cmd+=['--ro-bind',path,path]
    cmd+=['--bind',str(data),str(data),'--chdir',str(data),'--',str(app)]
    labels=[]
    for i in range(2):
        p=sub.Popen(cmd,env=env,stderr=open('app.log','a'))
        try:
            wait(lambda:nodes('frame','Counter'))
            time.sleep(.35)
            labels.append(next(w.get_name() for w in nodes('label') if w.get_name().startswith('Count ')))
            if i==0:
                field=nodes('text')[0]
                field.set_text_contents("17")
                assert A.Text.get_text(field,0,-1)=="17"
                mouse(nodes('button','Add')[0])
                labels.append(next(w.get_name() for w in nodes('label') if w.get_name().startswith('Count ')))
                ImageGrab.grab(xdisplay=os.environ['DISPLAY']).crop((0,0,340,210)).save(ROOT/'evidence/screenshots'/('product-'+name+'.png'))
                field.set_text_contents("-5")
                mouse(nodes('button','Add')[0])
                labels.append(next(w.get_name() for w in nodes('label') if w.get_name().startswith('Count ')))
            mouse(nodes('button','Close')[0])
            assert p.wait(4)==0
            time.sleep(.35)
        finally:
            if p.poll() is None: p.terminate()
    r=sub.run(cmd+['--report'],env=env,timeout=5,capture_output=True)
    item.update(labels=labels,report=[r.returncode,r.stdout.decode()],oracle=labels==['Count 0','Count 17','Count 12','Count 12'] and r.returncode==0 and r.stdout==b'12\n')
    save()
    print(name,labels,item['oracle'],flush=True)
d=display.Display()
try:
    ref=(ROOT/'campaign/fixtures/studio_counter.nim').read_text()
    mutant='\n'.join(l for l in ref.splitlines() if not l.startswith('discard g_signal_connect_data(add,'))+'\n'
    assert len(mutant)<len(ref)
    trial('reference',ref)
    trial('inert',mutant)
    assert [x.get('oracle') for x in log['trials']]==[True,False]
finally:
    if Path("app.log").exists(): print(Path("app.log").read_text()[-450:])
    shutil.rmtree(T)
