"""Exercise the actual exported GTK executable through AT-SPI."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import time
import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi
from PIL import ImageGrab

parser = argparse.ArgumentParser()
parser.add_argument("app")
parser.add_argument("--capture",type=Path)
parser.add_argument("--toggle-at",nargs=2,type=int,help="Coordonnées si le bouton GTK n'expose pas d'action AT-SPI")
options = parser.parse_args()
app = os.path.abspath(options.app)
Atspi.init()
def items(root, depth=0):
    if depth > 16:
        return
    yield root
    for i in range(root.get_child_count()):
        child = root.get_child_at_index(i)
        if child is not None:
            yield from items(child, depth + 1)

def own_widgets():
    tree = Atspi.get_desktop(0)
    for i in range(tree.get_child_count()):
        child = tree.get_child_at_index(i)
        if child and child.get_name() == Path(app).name:
            return list(items(child))
    return []

def until(predicate, seconds=8):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        v = predicate()
        if v:
            return v
        time.sleep(0.08)
    raise RuntimeError("Élément graphique attendu introuvable")

def control(role, name=None):
    for w in own_widgets():
        if w.get_role_name() == role and (name is None or name.lower() in w.get_name().lower()):
            return w

def activate(widget):
    act = widget.get_action_iface()
    for i in range(act.get_n_actions()):
        if act.get_action_name(i) in ("click", "activate", "toggle", "check.toggle") or act.get_n_actions()==1:
            assert act.do_action(i)
            return
    import ctypes
    bounds=widget.get_component_iface().get_extents(Atspi.CoordType.SCREEN)
    assert bounds.width>0 and bounds.height>0, bounds
    x11=ctypes.CDLL("libX11.so.6")
    inject=ctypes.CDLL("libXtst.so.6")
    x11.XOpenDisplay.restype=ctypes.c_void_p
    display=ctypes.c_void_p(x11.XOpenDisplay(None))
    assert display
    x,y = options.toggle_at or (bounds.x+bounds.width//2,bounds.y+bounds.height//2)
    inject.XTestFakeMotionEvent(display,0,x,y,0)
    inject.XTestFakeButtonEvent(display,1,1,0)
    inject.XTestFakeButtonEvent(display,1,0,0)
    x11.XFlush(display)
    x11.XCloseDisplay(display)

with tempfile.TemporaryDirectory() as data:
    env = dict(os.environ,NF_DATA_DIR=data,XDG_DATA_HOME=data,GSK_RENDERER="cairo",GDK_BACKEND="x11")
    def cli(*args):
        return subprocess.check_output([app,*args],env=env,text=True,timeout=5)
    proc = subprocess.Popen([app], env=env, stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    try:
        box = until(lambda: control("text") or control("entry"))
        box.get_editable_text_iface().set_text_contents("Rangement")
        activate(until(lambda: control("button","Ajouter")))
        until(lambda: "1\topen\tRangement\n" == cli("list"))
        def find_done():
            for node in own_widgets():
                name=node.get_name().lower()
                role=node.get_role_name()
                if role=="check box" or (role=="button" and (("termin" in name) or ("cocher" in name))):
                    return node
        until(lambda: any(node.get_role_name() == "label" and "Rangement" in node.get_name()
                          for node in own_widgets()))
        done_button = until(find_done)
        if done_button.get_role_name() == "button":
            box.get_editable_text_iface().set_text_contents("1")
        activate(done_button)
        until(lambda: "1\tdone\tRangement\n" == cli("list"))
        if options.capture:
            ImageGrab.grab().crop((0,0,640,480)).save(options.capture)
    finally:
        proc.terminate()
        proc.wait(timeout=10)
    proc = subprocess.Popen([app],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    try:
        until(lambda: any("Rangement" in node.get_name() for node in own_widgets()))
        assert cli("list") == "1\tdone\tRangement\n"
    finally:
        proc.terminate()
        proc.wait(timeout=10)
    print("GTK_INTERACTION_OK ajout, action terminer, persistance après relance")
