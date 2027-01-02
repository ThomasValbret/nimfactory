"""C01-Q. Each scenario runs in a private Xvfb session and a fresh registry."""
from contextlib import contextmanager
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import time

import test_c01_gtk as g
from test_c01_gtk import A, X, XK, screen, xtest


def counts():
    return g.rows("""SELECT (SELECT count(*) FROM runs),
        (SELECT count(*) FROM events), (SELECT count(*) FROM effects)""")[0]


def draft(run):
    [(owner, key, revision, body)] = g.rows("""SELECT project,id,revision,body
        FROM studio_drafts_v1 WHERE run=?""", run)
    return owner, key, revision, json.loads(body)


def chord(*keys):
    codes = [screen.keysym_to_keycode(XK.string_to_keysym(k)) for k in keys]
    assert all(codes)
    for code in codes:
        xtest.fake_input(screen, X.KeyPress, code)
    for code in reversed(codes):
        xtest.fake_input(screen, X.KeyRelease, code)
    screen.sync()
    time.sleep(.10)


def focus(index):
    field = g.control(index)
    g.mouse(field)
    assert field.get_state_set().contains(A.StateType.FOCUSED), index


def frames(pid):
    desktop = A.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app and app.get_process_id() == pid:
            return [w for w in g.elements(app) if w.get_role_name() == 'frame'
                    and w.get_name() == 'NimFactory Studio']
    return []


class Studio:
    def __init__(self, process, errors):
        self.process, self.errors = process, errors
        g.wait(lambda: frames(process.pid))
        [self.frame] = frames(process.pid)
        pid_atom = screen.intern_atom('_NET_WM_PID')
        [self.win] = [w for w in screen.screen().root.query_tree().children
                      if w.get_wm_name() == 'NimFactory Studio'
                      and w.get_full_property(pid_atom, X.AnyPropertyType).value[0] == process.pid]
        self.activate()
        g.wait(lambda: g.nodes(name='Construire') and 'done' in g.status())

    def activate(self):
        assert self.process.poll() is None and self.frame.get_process_id() == self.process.pid
        self.win.configure(stack_mode=X.Above, x=0, y=0)
        self.win.set_input_focus(X.RevertToParent, X.CurrentTime)
        screen.sync()
        assert screen.get_input_focus().focus.id == self.win.id
        g.scope = self.frame

    def close(self):
        self.activate()
        g.request_close(self.win)
        assert self.process.wait(timeout=5) == 0
        g.scope = None


@contextmanager
def studio():
    errors = Path(f'studio-{time.monotonic_ns()}.log')
    with errors.open('wb') as log:
        proc = subprocess.Popen([g.BIN / 'nfstudio'], stdout=subprocess.DEVNULL, stderr=log)
        try:
            yield Studio(proc, errors)
        finally:
            # All successful paths have already observed a normal close.
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)


def open_file():
    g.fill(4, 'app.py')
    g.click('Ouvrir')
    assert g.status() == 'Brouillon de app.py'


def selector(window):
    # GtkCellView exposes no label through AT-SPI. Compare the rendered
    # selection, away from the border, with a known alpha and a beta control.
    focus(5)
    time.sleep(.25)
    rect = g.nodes('combo box')[0].get_extents(A.CoordType.WINDOW)
    assert rect.width >= 160 and rect.height >= 20
    image = window.win.get_image(rect.x + 12, rect.y + rect.height // 2 - 8,
                                 144, 16, X.ZPixmap, 0xffffffff)
    return sha256(image.data).digest()


def copy_editor():
    focus(5)
    chord('Control_L', 'a')
    chord('Control_L', 'c')
    # Retrieve the actual CLIPBOARD selection from the private X server.
    target = screen.screen().root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
    try:
        prop = screen.intern_atom('C01_TEST_COPY')
        target.convert_selection(screen.intern_atom('CLIPBOARD'), screen.intern_atom('UTF8_STRING'),
                                 prop, X.CurrentTime)
        screen.sync()
        g.wait(lambda: target.get_full_property(prop, X.AnyPropertyType) is not None)
        return target.get_full_property(prop, X.AnyPropertyType).value.decode()
    finally:
        target.destroy()


def q01():
    beta = g.build('beta')
    alpha = g.build('alpha')
    before = counts()
    assert before[0] == 2 and before[2] == 0
    # Normal close seeds a shared id and revision, without a saved overlay.
    with studio() as seed:
        open_file()
        g.fill(1, 'alpha plus seven')
        g.fill(3, '0')
        seed.close()
    project, key, rev, base = draft(alpha)
    assert project == 'alpha' and rev == 1 and not base['edits'] and base['code'] == g.source
    assert base['currentFile'] == base['filePath'] == 'app.py'
    left, right = (g.source + '# q01-' + tag + '\n' for tag in ('writer-a', 'local-b'))
    ref = 'draft:' + key
    conflict = 'Brouillon modifié dans une autre fenêtre. Conservez vos modifications avant de quitter.'

    def unchanged(expected):
        assert draft(alpha) == expected
        assert not g.rows("SELECT 1 FROM studio_drafts_v1 WHERE project='beta' OR run=?", beta)
        assert counts() == before and not g.rows("SELECT 1 FROM events WHERE kind='model_dispatched'")

    with studio() as a, studio() as b:
        assert a.process.pid != b.process.pid and a.win.id != b.win.id
        for window, code in ((a, left), (b, right)):
            window.activate()
            open_file()
            assert g.text(0) == 'alpha' and g.text(5) == g.source
            g.fill(5, code)
        selected = selector(b)
        unchanged((project, key, rev, base))
        a.activate()
        g.click('Enregistrer le brouillon')
        saved = (project, key, rev + 1, dict(base, code=left, importPath=ref,
                 edits=[dict(path='app.py', content=left)]))
        unchanged(saved)
        assert g.text(2) == ref and g.text(5) == left and selector(a) == selected
        print('C01-Q01.a two PIDs and XIDs, shared alpha/app.py, revision 1 -> 2, exact A overlay', flush=True)

        def rejected():
            g.wait(lambda: g.status() == conflict)
            assert b.process.poll() is None and selector(b) == selected
            assert [g.text(i) for i in (0, 1, 2, 4, 5)] == ['alpha', base['prompt'], '', 'app.py', right]
            unchanged(saved)
            # Distinct diagnostic proves there is still an open, dirty file.
            # It also prevents a previous conflict message satisfying the next test.
            g.click('Ouvrir')
            assert 'Enregistrez le fichier ouvert' in g.status()

        b.activate()
        g.click('Enregistrer le brouillon')
        rejected()
        g.select(1)
        rejected()
        g.request_close(b.win)
        rejected()
        recovered = copy_editor()
        assert recovered == right
        print('C01-Q01.b save, switch and normal close refused, B clipboard exact, no beta draft', flush=True)
        # Discard only the already copied edit, back to the original r1 buffer.
        g.fill(5, base['code'])
        b.close()
        unchanged(saved)
        with studio() as stale:
            assert g.text(5) == left and g.text(2) == ref and selector(stale) == selected
            a.activate()
            newer = left + '# second save\n'
            g.fill(5, newer)
            g.click('Enregistrer le brouillon')
            latest = (project, key, rev + 2, dict(saved[3], code=newer,
                      edits=[dict(path='app.py', content=newer)]))
            unchanged(latest)
            assert g.text(5) == newer
            stale.activate()
            g.click('Enregistrer le brouillon')
            assert 'Brouillon enregistré' in g.status() and g.text(5) == left
            unchanged(latest)
            g.click('Construire')
            g.wait(lambda: 'Commande arrêtée' in g.status())
            assert 'Provenance incompatible.' in stale.errors.read_text()
            assert g.text(5) == left and g.text(2) == ref and selector(stale) == selected
            unchanged(latest)
            stale.close()
        a.close()
    unchanged(latest)
    print(f'C01-Q01.c unchanged B at r2, save reports saved without write, build refused by nf at r3, runs/events/effects={before}', flush=True)
    with studio() as reopened:
        assert g.text(5) == newer and g.text(2) == ref and selector(reopened) == selected
        # Positive discriminator for the rendered selector, after all conflict checks.
        g.select(1)
        assert g.text(0) == 'beta' and selector(reopened) != selected
        reopened.close()
    assert counts() == before and draft(alpha) == latest
    print('C01-Q01.d current A recovered on reopen, selector distinguishes beta, no production command admitted', flush=True)



# Visible code, user prompt, import, export, then the editable plan tab.
FIELDS = {5: 'code', 1: 'prompt', 2: 'importPath', 6: 'exportPath', 'plan': 'workflow'}
UNDO = ('Control_L', 'z')
REDO = ('Control_L', 'Shift_L', 'z')


def history(field, before, insert, *, leave_undone=False):
    focus(field)
    if field == 'plan' and not leave_undone:
        # Type *inside* the title, keeping the workflow executable.
        offset = before.index('"title": "') + len('"title": "')
        chord('Control_L', 'Home')
        g.press(*(['Right'] * offset))
    else:
        offset = len(before)
        chord('Control_L', 'End')
    after = before[:offset] + insert + before[offset:]
    g.press(*insert)
    assert g.text(field) == after, (field, 'typing')
    chord(*UNDO)
    assert g.text(field) == before, (field, 'undo')
    if leave_undone:
        return before
    chord(*REDO)
    assert g.text(field) == after, (field, 'redo')
    return after


def exercise_history(marker):
    open_file()
    initial = {5: g.source + '# ', 1: '', 2: '', 6: '', 'plan': json.dumps(dict(g.plan, title=''))}
    expected = {}
    for field in FIELDS:
        if field == 'plan':
            g.click('Plan éditable')
        g.fill(field, initial[field])
        expected[field] = history(field, initial[field], marker)
    assert json.loads(expected['plan'])['title'] == marker
    g.click('Code')
    return expected


def check_fields(project, expected, *, shortcuts=False, pending=False):
    assert g.text(0) == project and g.text(4) == 'app.py'
    for field, value in expected.items():
        if field == 'plan':
            g.click('Plan éditable')
        assert g.text(field) == value, (project, field, 'restored')
        if shortcuts:
            focus(field)
            # Also try redo *first* for an outgoing owner with a pending redo.
            for keys in (REDO, UNDO, REDO):
                chord(*keys)
                assert g.text(field) == value, (project, field, keys)
        if pending:
            history(field, value, 'latentbeta', leave_undone=True)
    g.click('Code')


def check_persisted(project, run, expected):
    owner, key, revision, body = draft(run)
    assert owner == project and body['currentFile'] == body['filePath'] == 'app.py'
    for field, name in FIELDS.items():
        assert body[name] == expected[field], (project, field)
    return key, revision


def published(runs):
    files = {}
    for run in runs:
        directory = g.ROOT / 'runs' / run / 'published'
        assert (directory / 'source/app.py').is_file() and (directory / 'app.tar.gz').is_file()
        for path in directory.rglob('*'):
            if path.is_file():
                files[path] = sha256(path.read_bytes()).digest()
    return files


def q02():
    beta, older, current = g.build('beta'), g.build('alpha'), g.build('alpha')
    originals = (beta, older, current)
    digests = published(originals)
    before = counts()
    assert before[0] == 3 and before[2] == 0
    code = g.source + '# alphatwo\n'
    workflow = dict(g.plan, title='alphatwo')
    with studio() as window:
        open_file()
        g.fill(5, code)
        g.fill(1, 'alphatwo plus seven')
        g.fill(3, '0')
        g.fill(6, 'alphatwoexport')
        g.click('Enregistrer le brouillon')
        ref = g.text(2)
        assert ref == 'draft:' + draft(current)[1]
        g.click('Plan éditable')
        g.fill('plan', json.dumps(workflow))
        g.click('Code')
        target = {5: code, 1: 'alphatwo plus seven', 2: ref, 6: 'alphatwoexport',
                  'plan': json.dumps(workflow)}

        g.select(2)
        assert g.text(0) == 'beta'
        b = exercise_history('betahistory')
        print('C01-Q02.a beta keyboard insert, undo, redo exact in code, prompt, import, export and plan', flush=True)
        g.select(0)
        check_fields('alpha', target, shortcuts=True)
        check_persisted('beta', beta, b)
        g.select(2)
        check_fields('beta', b, pending=True)
        g.select(0)
        check_fields('alpha', target, shortcuts=True)
        print('C01-Q02.b beta -> alpha, same five fields checked after each shortcut, including pending redo', flush=True)

        g.select(1)
        assert g.text(0) == 'alpha'
        old = exercise_history('alphaone')
        g.select(0)
        check_fields('alpha', target, shortcuts=True)
        check_persisted('alpha', older, old)
        g.select(1)
        check_fields('alpha', old)
        g.select(2)
        check_fields('beta', b)
        window.close()
    assert counts() == before
    print('C01-Q02.c two alpha versions, old history exercised and both buffers restored', flush=True)

    with studio() as reopened:
        check_fields('alpha', target, shortcuts=True)
        g.select(2)
        check_fields('beta', b)
        g.select(1)
        check_fields('alpha', old)
        g.select(0)
        check_fields('alpha', target, shortcuts=True)
        key, rev = check_persisted('alpha', current, target)
        assert counts() == before
        print('C01-Q02.d normal reopen and return to current alpha, three complete buffers intact', flush=True)
        g.click('Exécuter le plan')
        g.wait(lambda: counts()[0] == 4)
        g.ready()
        [(parent, state, raw)] = g.rows("""SELECT parent_release,state,request FROM runs
            WHERE project='alpha' AND id NOT IN (?,?)""", older, current)
        assert parent == current and state == 'done'
        assert json.loads(raw) == dict(
            workflow=workflow, prompt=target[1], profile='auto', base=[dict(path='app.py', content=code)],
            oracle=[], script=g.replay, limit='0',
            studioDraft=dict(version=1, id=key, revision=str(rev), run=current, project='alpha'))
        reopened.close()
    assert published(originals) == digests
    after = counts()
    assert after[0] == 4 and after[1] > before[1] and after[2] == 0
    assert not g.rows("SELECT 1 FROM events WHERE kind='model_dispatched'")
    print(f'C01-Q02.e complete alpha request exact, three prior releases unchanged, runs/events/effects={before}->{after}', flush=True)


if __name__ == '__main__':
    g.cli('init', '--limit:0')
    {'q01': q01, 'q02': q02}[sys.argv[2]]()
