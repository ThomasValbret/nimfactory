"""C01. Pilote AT-SPI/X11 adapté de campaign/studio_gtk.py, audit 311450097200006a0f190475d385c8b6fae37551."""
import json
import os
from pathlib import Path
import sqlite3
import subprocess as sub
import sys
import time

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi as A
from Xlib import X, XK, display
from Xlib.ext import xtest

BIN = Path(sys.argv[1])
os.chdir(os.environ["HOME"])
ROOT = Path.cwd() / "state"
os.environ.update(NF2_ROOT=str(ROOT), C01_BIN=str(BIN))
# The shim only adds the existing CLI replay option. No substitute for nf.
shim = Path.cwd() / "replay-only"
shim.write_text('''#!/bin/sh
set -eu
if [ "$1" = build ]; then set -- "$@" "--replay:$HOME/replay.json"; fi
exec "$C01_BIN/nf" "$@"
''')
shim.chmod(0o700)
os.environ["NF2_BINARY"] = str(shim)
marker = "C01_BETA_ONLY_9fc27a"
plan = dict(title="Addition", intent="Ajouter sept", question="", profile="python",
            entry="app.py", obligations=["Ajouter sept"],
            work=[dict(name="app", paths=["app.py"], dependencies=[], objective="Calcul")],
            probes=[dict(name="zero", steps=[dict(args=["0"], stdinText="", stdinHex="",
                    stdoutText="7\n", stderrText="", exit=0)])])
source = "import sys\nprint(int(sys.argv[1]) + 7)\n"
replay = {"plan-0":plan, "code-app":{"files":[{"path":"app.py", "content":source}]}}
Path("replay.json").write_text(json.dumps(replay))
screen = display.Display()


def cli(*args):
    return json.loads(sub.check_output([BIN / "nf", *args], timeout=30))


def rows(sql, *args):
    with sqlite3.connect(f"file:{ROOT}/control.sqlite?mode=ro", uri=True) as db:
        return db.execute(sql, args).fetchall()


def elements(node):
    if node:
        yield node
        for i in range(node.get_child_count()):
            yield from elements(node.get_child_at_index(i))


def nodes(role=None, name=None):
    return [w for w in elements(A.get_desktop(0))
            if (role is None or w.get_role_name() == role)
            and (name is None or w.get_name() == name)]


def wait(fn, timeout=10):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if fn():
            return
        time.sleep(.1)
    raise AssertionError(f"timeout {fn}")


def open_studio():
    global studio
    studio = sub.Popen([BIN / "nfstudio"], stdout=sub.DEVNULL)
    wait(lambda: nodes(name="Construire"))
    time.sleep(.7)


def mouse(w):
    r = w.get_extents(A.CoordType.WINDOW)
    assert r.width > 0 and r.height > 0
    xtest.fake_input(screen, X.MotionNotify, x=r.x+r.width//2, y=r.y+r.height//2)
    for k in (X.ButtonPress, X.ButtonRelease):
        xtest.fake_input(screen, k, 1)
    screen.sync()
    time.sleep(.15)


def press(*keys):
    for k in keys:
        v = screen.keysym_to_keycode(XK.string_to_keysym(k))
        for t in (X.KeyPress, X.KeyRelease):
            xtest.fake_input(screen, t, v)
    screen.sync()
    time.sleep(.18)


def click(name):
    mouse(nodes(name=name)[0])


def text(index):
    return A.Text.get_text(nodes('text')[index], 0, -1)


def fill(index, value):
    assert nodes('text')[index].set_text_contents(value)
    wait(lambda: text(index) == value)


def select(index):
    mouse(nodes('combo box')[0])
    press('Home', *(['Down'] * index), 'Return')


def build(project):
    result = cli('build', '--project:'+project, '--prompt:Add seven',
                 '--replay:replay.json', '--budget:0')
    assert result['status'] == 'done'
    return result['run']


def witness():
    global alpha, beta
    cli('init', '--limit:0')
    alpha, beta = build('alpha'), build('beta')
    open_studio()
    fill(4, 'app.py')
    click('Ouvrir')
    assert text(5) == source
    fill(5, source + '# ' + marker + '\n')
    click('Enregistrer le brouillon')
    fill(1, marker + '_PROMPT')
    click('Plan éditable')
    fill(5, json.dumps(dict(plan, title=marker + '_PLAN')))
    click('Code')
    select(1)
    assert text(0) == 'alpha'
    fields_clean = all(marker not in text(i) for i in [1, 5])
    fill(1, 'Alpha plus seven')
    fill(3, '0')
    click('Construire')
    wait(lambda: rows("SELECT id FROM runs WHERE project='alpha' AND id<>? AND state='done'", alpha))
    [(request,)] = rows("SELECT request FROM runs WHERE project='alpha' AND id<>?", alpha)
    payload = json.loads(request)
    contaminated = marker in json.dumps(payload['base'])
    effects = rows('SELECT count(*) FROM effects')[0][0]
    print(json.dumps(dict(test="C01-GTK-01", alpha_done=True, beta_in_alpha_base=contaminated,
                          fields_clean=fields_clean, effects=effects)), flush=True)
    assert not contaminated, 'Le brouillon beta est dans runs.request.base de alpha'
    assert fields_clean and marker not in request and effects == 0
    assert payload['base'] == [dict(path="app.py", content=source)]
    assert payload['prompt'] == 'Alpha plus seven' and payload['workflow'] is None


try:
    witness()
finally:
    if 'studio' in globals() and studio.poll() is None:
        studio.terminate()
        studio.wait(timeout=5)
