"""L-live. Les seules sorties conservées sont typées et filtrées."""
from pathlib import Path
import hashlib, os, time, subprocess as sub, json, re
import gi
gi.require_version("Atspi","2.0")
from gi.repository import Atspi as A
from Xlib import X, display, protocol
from Xlib.ext import xtest
from Xlib.protocol import event
log={"sha":"c61d726e381c71d4dfe236f7a147155abde94ab5","case":"D5_gtk","sha256":hashlib.sha256(Path('/pkg/app').read_bytes()).hexdigest(),"status":"BLOQUÉ","labels":[],"returns":[]}
def save(): Path('/obs/live.json').write_text(json.dumps(log,indent=2,ensure_ascii=False))
save()
def tree(a,depth=0):
    if not a or depth>18: return
    yield a
    for i in range(min(32,a.get_child_count())):
        yield from tree(a.get_child_at_index(i),depth+1)
def nodes(role,name=None):
    return [w for w in tree(A.get_desktop(0)) if w.get_role_name()==role and (name is None or w.get_name()==name)]
def wait(f):
    end=time.monotonic()+20
    while time.monotonic()<end:
        if f(): return
        time.sleep(.2)
    raise RuntimeError('timeout')
def mouse(w):
    r=w.get_extents(A.CoordType.WINDOW)
    assert r.width>0 and r.height>0
    xtest.fake_input(d,X.MotionNotify,x=r.x+r.width//2,y=r.y+r.height//2)
    for k in [X.ButtonPress,X.ButtonRelease]: xtest.fake_input(d,k,1)
    d.sync()
    time.sleep(.5)
def read():
    labels=[w.get_name() for w in nodes('label')]
    log['labels'].append(next((x for x in labels if re.fullmatch(r'Count -?[0-9]{1,14}',x)),None))
    save()
d=display.Display()
A.get_desktop(0)
cmd=['bwrap','--unshare-pid','--unshare-net','--die-with-parent','--new-session','--cap-drop','ALL','--dev','/dev','--tmpfs','/tmp']
for path in ['/usr','/lib','/lib64','/bin','/etc','/tmp/.X11-unix',os.environ['XAUTHORITY'],os.environ['XDG_RUNTIME_DIR'],'/pkg']:
    cmd+=['--ro-bind',path,path]
address=os.environ['DBUS_SESSION_BUS_ADDRESS']
if address.startswith('unix:path='):
    path=address.split('=',1)[1].split(',')[0]
    cmd+=['--ro-bind',path,path]
cmd+=['--bind','/tmp/state','/state','--tmpfs','/scratch','--chdir','/scratch','--setenv','HOME','/scratch','--setenv','NF_DATA_DIR','/state',
      '--','/usr/bin/prlimit','--as=4294967296','--cpu=10','--nofile=128','--fsize=33554432','--','/pkg/app']
try:
    for i in range(2):
        p=sub.Popen(cmd,stdout=sub.DEVNULL,stderr=sub.DEVNULL)
        try:
            log['phase']='ouverture '+str(i)
            wait(lambda:nodes('button','Add') and nodes('text'))
            time.sleep(.4)
            read()
            if i==0:
                log['phase']='interaction'
                for n in ('17','-5'):
                    field=nodes('text')[0]
                    field.set_text_contents(n)
                    assert A.Text.get_text(field,0,-1)==n
                    mouse(nodes('button','Add')[0])
                    read()
            log['phase']='fermeture'
            # Même geste WM_DELETE_WINDOW qu'un gestionnaire de fenêtres X11.
            if nodes("button","Close"):
                mouse(nodes("button","Close")[0])
            else:
                win=next(w for w in d.screen().root.query_tree().children if w.get_geometry().width>100 and w.get_attributes().map_state==X.IsViewable)
                win.send_event(event.ClientMessage(window=win,client_type=d.intern_atom('WM_PROTOCOLS'),data=(32,[d.intern_atom('WM_DELETE_WINDOW'),X.CurrentTime,0,0,0])))
                d.sync()
            log['returns'].append(p.wait(6))
            time.sleep(.6)
        finally:
            if p.poll() is None: p.terminate()
    log['phase']='rapport'
    with open('/tmp/report','wb') as stdout:
        r=sub.run(cmd+['--report'],timeout=8,stdout=stdout,stderr=sub.DEVNULL)
    log['returns'].append(r.returncode)
    log['report_ok']=Path('/tmp/report').read_bytes()==b'12\n'
    log['state_files']=sum(1 for _ in Path("/tmp/state").iterdir())
    log['oracle']=log['labels']==['Count 0','Count 17','Count 12','Count 12'] and log['report_ok'] and log['returns']==[0,0,0]
    log['status']='OBSERVÉ'
except Exception as exc:
    log['error']=type(exc).__name__
    if 'p' in globals(): log['process_return']=p.poll()
finally:
    save()
    print(log)
