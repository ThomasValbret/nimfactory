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
from Xlib import X, XK, display, protocol
from Xlib.ext import xtest

BIN = Path(sys.argv[1]).resolve()
if not (os.environ.get("TMPDIR") == os.environ.get("XDG_RUNTIME_DIR") == os.environ["HOME"]):
    raise SystemExit("Bureau temporaire requis. Utilisez bash tests/c01_gtk.sh.")
os.chdir(os.environ["HOME"])
ROOT = Path.cwd() / "state"
os.environ.update(NF2_ROOT=str(ROOT), C01_BIN=str(BIN))
# The shim only adds the existing CLI replay option. No substitute for nf.
shim = Path.cwd() / "replay-only"
shim.write_text('''#!/bin/sh
set -eu
if [ "$1" = build ]; then
  set -- "$@" "--replay:$HOME/replay.json"
  if [ -f "$HOME/hold" ]; then
    touch "$HOME/waiting"
    for i in $(seq 1 200); do [ -f "$HOME/hold" ] || break; sleep .05; done
  fi
fi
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


# C01-Q binds this to the AT-SPI frame of the X11 window it has focused.
scope = None


def nodes(role=None, name=None):
    return [w for w in elements(scope if scope is not None else A.get_desktop(0))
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


def control(index):
    # GTK 4.6 exposes all four notebook pages, including hidden editors.
    # Later GTK exposes only the current page. Both layouts end with export.
    fields = nodes('text')
    assert len(fields) in (7, 11), len(fields)
    if index == 'plan':
        editor = fields[8 if len(fields) == 11 else 5]
        assert editor.get_state_set().contains(A.StateType.FOCUSED)
        return editor
    return fields[-1 if index == 6 else index]


def text(index):
    # GTK 4.6 clamps a negative end offset to zero on GtkEditable.
    field = control(index)
    return A.Text.get_text(field, 0, A.Text.get_character_count(field))


def fill(index, value):
    assert control(index).set_text_contents(value)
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
    assert json.loads(text('plan'))['title'] == 'Addition'
    fill('plan', json.dumps(dict(plan, title=marker + '_PLAN')))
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


def request_close(win):
    win.send_event(protocol.event.ClientMessage(window=win, client_type=screen.intern_atom("WM_PROTOCOLS"),
                   data=(32, [screen.intern_atom("WM_DELETE_WINDOW"), X.CurrentTime, 0, 0, 0])))
    screen.sync()


def close_window():
    win = next(w for w in screen.screen().root.query_tree().children
               if w.get_geometry().width == 1160)
    request_close(win)
    assert studio.wait(timeout=5) == 0
    wait(lambda: not nodes(name="Construire"))


def status():
    return nodes('label')[-1].get_name()


def ready():
    wait(lambda: nodes(name="Construire")[0].get_state_set().contains(A.StateType.SENSITIVE))


def exercise():
    ready()
    assert text(0) == "alpha"
    select(1)  # newest first: alpha-2, beta, alpha-1
    assert text(0) == "beta" and marker in text(5) and text(2).startswith("draft:")
    ref = text(2)
    beta_dest = str(Path.cwd() / 'beta-export')
    fill(-1, beta_dest)
    fill(3, '0')
    before = rows("SELECT id, request FROM runs")
    fill(0, 'alpha')
    for button in ['Construire', 'Amender la mission', 'Enregistrer le brouillon', 'Exporter',
                   'Exécuter le plan', 'Pause', 'Annuler', 'Reprendre']:
        click(button)
        assert 'Sélection incohérente' in status(), (button, status())
    assert before == rows("SELECT id, request FROM runs") and not Path(beta_dest).exists()
    fill(0, 'beta')
    print("C01-GTK-02 manual owner change refused across eight actions", flush=True)
    fill(5, text(5) + "# UNSAVED_ONLY\n")
    click('Plan éditable')
    assert json.loads(text("plan"))["title"] == marker + "_PLAN"
    fill('plan', json.dumps(dict(plan, title=marker + '_PLAN_EDIT')))
    click('Code')
    mouse(nodes('combo box')[0])
    press('Down', 'Escape')
    assert text(0) == 'beta' and 'UNSAVED_ONLY' in text(5)
    print("C01-GTK-03 cancelled selection retained pending edits", flush=True)

    for index, tag in [(2, "ALPHA_ONE"), (0, "ALPHA_TWO")]:
        select(index)
        assert text(0) == 'alpha' and text(2) == '' and text(5) == '' and text(-1) == ''
        click('Enregistrer le brouillon')
        assert 'Ouvrez un fichier' in status()
        fill(4, 'app.py')
        click('Ouvrir')
        assert text(5) == source
        fill(5, source + '# ' + tag + '\n')
        click('Enregistrer le brouillon')
        assert text(2).startswith("draft:") and text(2) != ref
        fill(1, tag)
        fill(-1, str(Path.cwd() / tag))
    for i in range(20):
        is_beta = i % 2 == 0
        select(1 if is_beta else 0)
        tag = marker if is_beta else 'ALPHA_TWO'
        assert text(0) == ('beta' if is_beta else 'alpha')
        assert tag in text(1) and tag in text(5) and text(4) == 'app.py'
        assert (text(2) == ref) == is_beta
        assert text(-1) == (beta_dest if is_beta else str(Path.cwd() / 'ALPHA_TWO'))
    select(2)
    assert 'ALPHA_ONE' in text(5) and text(1) == 'ALPHA_ONE'
    select(1)
    assert 'UNSAVED_ONLY' in text(5)
    print("C01-GTK-04 20 alternations, two alpha versions, distinct editor and export values", flush=True)
    fill(5, text(5) + '# CLOSE_EDIT\n')
    close_window()
    open_studio()
    select(1)
    assert 'CLOSE_EDIT' in text(5) and text(2) == ref
    click('Plan éditable')
    assert json.loads(text("plan"))['title'] == marker + '_PLAN_EDIT'
    click('Code')
    print("C01-GTK-05 restored unsaved code and hidden plan after WM_DELETE_WINDOW", flush=True)

    Path('hold').touch()
    beta_source = source + '# VERSION_B2\n'
    later = json.loads(json.dumps(replay))
    later['code-app']['files'][0]['content'] = beta_source
    Path('replay.json').write_text(json.dumps(later))
    click('Exécuter le plan')
    wait(lambda: Path('waiting').exists())
    select(0)
    assert text(0) == 'alpha'
    alpha_view = [text(i) for i in range(7)]
    old_status = status()
    Path('hold').unlink()
    ready()
    time.sleep(.65)
    assert alpha_view == [text(i) for i in range(7)] and old_status == status(), status()
    [(req, state)] = rows("SELECT request,state FROM runs WHERE project='beta' AND id<>?", beta)
    body = json.loads(req)
    assert body['studioDraft']['run'] == beta and body['studioDraft']['project'] == 'beta'
    assert 'draft:' + body['studioDraft']['id'] == ref
    assert body['workflow']['title'] == marker + '_PLAN_EDIT' and state == 'done'
    assert marker in body['base'][0]['content'] and 'UNSAVED_ONLY' not in req
    assert body['prompt'] == marker + '_PROMPT'
    print("C01-GTK-06 late beta command and valid edited plan, alpha unchanged", flush=True)
    click('Exporter')
    ready()
    exported = Path('ALPHA_TWO/source/app.py')
    assert exported.read_text() == source
    click('Exporter')
    ready()
    assert 'arrêtée' in status() and exported.read_text() == source
    assert not Path(beta_dest).exists()
    select(0)
    assert text(0) == 'beta' and not text(-1)
    fill(-1, beta_dest)
    click('Exporter')
    ready()
    assert Path(beta_dest, 'source/app.py').read_text() == beta_source
    print("C01-GTK-07 exact export per version and no overwrite", flush=True)
    select(1)
    assert text(0) == 'alpha'
    fill(2, ref)
    click('Construire')
    assert 'interne refusé' in status() and len(rows('SELECT id FROM runs')) == 4
    fill(2, '')
    print("C01-GTK-08 injected draft URI refused", flush=True)
    folder = Path.cwd() / "external"
    folder.mkdir()
    (folder / "outside.txt").write_text("EXTERNAL")
    fill(0, 'gamma')
    click('Nouveau')
    assert text(0) == 'gamma' and not any(text(k) for k in (1, 2, 4, 5, 6))
    fill(1, 'External input')
    fill(2, str(folder))
    fill(3, '0')
    Path('replay.json').write_text(json.dumps(replay))
    click('Construire')
    ready()
    [(req, state)] = rows("SELECT request,state FROM runs WHERE project='gamma'")
    assert json.loads(req)['base'] == [dict(path="outside.txt",content="EXTERNAL")]
    assert state == 'done' and (folder / 'outside.txt').read_text() == 'EXTERNAL'
    print("C01-GTK-09 explicit new context and external source", flush=True)

    slow = json.loads(json.dumps(replay))
    slow["code-app"]["files"][0]["content"] = "import time\ntime.sleep(2)\n" + source
    Path('slow.json').write_text(json.dumps(slow))
    task = sub.Popen([BIN / 'nf', 'build', '--project:slow', '--prompt:slow',
                      '--replay:slow.json', '--budget:0'], stdout=sub.DEVNULL)
    try:
        wait(lambda: rows("SELECT 1 FROM runs WHERE project='slow' AND state='verifying'"))
        time.sleep(.45)
        select(0)
        assert text(0) == 'slow'
        click('Pause')
        assert task.wait(timeout=10) == 3
        assert rows("SELECT state FROM runs WHERE project='slow'") == [('paused',)]
        click('Reprendre')
        wait(lambda: rows("SELECT 1 FROM runs WHERE project='slow' AND state='verifying'"))
        click('Annuler')
        select(1)
        assert text(0) == 'gamma'
        ready()
        assert rows("SELECT state FROM runs WHERE project='slow'") == [('cancelled',)]
        assert text(0) == 'gamma' and 'gamma' in status() and 'slow' not in status()
        assert not rows("SELECT 1 FROM runs WHERE project!='slow' AND stop!=''")
        print("C01-GTK-10 pause, resume, cancel addressed to slow, late completion ignored", flush=True)
    finally:
        if task.poll() is None:
            task.terminate()
            task.wait(timeout=5)
    count = rows("SELECT count(*) FROM runs")
    close_window()
    open_studio()
    assert count == rows("SELECT count(*) FROM runs") and not rows('SELECT * FROM effects')
    assert not rows("SELECT 1 FROM events WHERE kind='model_dispatched'")
    print('C01-GTK-11 no automatic relaunch, zero reservations, zero dispatch', flush=True)
    close_window()


if __name__ == "__main__":
    try:
        witness()
        if sys.argv[2] == "full":
            exercise()
    finally:
        if 'studio' in globals() and studio.poll() is None:
            studio.terminate()
            studio.wait(timeout=5)
