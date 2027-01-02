"""Real, offline NF2 runs. Oracle and replay files live outside the candidate mounts."""
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess as sp
import sys
import tempfile
import time

NF = Path(sys.argv[1]).resolve()
BASELINE = '--baseline' in sys.argv
ENV = dict(PATH='/opt/nim-2.4.2/bin:/usr/bin:/bin', LANG='C.UTF-8', TZ='UTC')
PROMPT = 'Print ok and LF for ok. For stop return 124 immediately without output.'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def probe(arg, code, output=''):
    return dict(name=arg, steps=[dict(args=[arg], exit=code, stdinHex='',
                                      stdoutHex=output.encode().hex(), stderrHex='')])


def fixture(code, expected=124, profile='python'):
    path = 'main.' + ('py' if profile == 'python' else 'nim')
    plan = dict(title='Return value', intent=PROMPT, question='', entry=path, profile=profile,
                obligations=[PROMPT], work=[dict(name='app', paths=[path], dependencies=[], objective=PROMPT)],
                probes=[probe('ok', 0, 'ok\n'), probe('stop', expected)])
    files = dict(files=[dict(path=path, content=code)])
    # An unchanged repair must stop on the repeated candidate, never on a missing replay.
    return {'plan-0': plan, 'code-app': files, **{f'repair-{n}': files for n in range(1, 4)}}


def program(effect):
    return f'import sys,time\nif sys.argv[1]=="stop": {effect}\nprint("ok")\n'


def cli(*args):
    start = time.monotonic()
    p = sp.run([NF, *args, '--root:'+str(root)], cwd=work, env=ENV, capture_output=True, timeout=100)
    assert p.returncode in (0, 3), (args, p.returncode, p.stderr[-500:])
    response = json.loads(p.stdout)
    assert 'rejeu absent' not in p.stdout.decode().lower()
    return response, p.returncode, round(time.monotonic()-start, 3)


def observe(path, executable=False):
    # Independent deadline. Bind only the synthetic file or the exported tree.
    argv = ['bwrap', '--unshare-all', '--die-with-parent', '--new-session', '--cap-drop', 'ALL',
            '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp', '--chdir', '/tmp']
    for d in ['/usr','/bin','/lib','/lib64']:
        argv += ['--ro-bind',d,d]
    argv += ['--ro-bind',path,'/fixture','--']
    argv += ['/fixture/bin/app'] if executable else ['/usr/bin/python3','/fixture']
    try:
        p = sp.run([*argv, 'stop'], capture_output=True, env=ENV, timeout=2)
    except sp.TimeoutExpired:
        return 'deadline'
    assert not p.stdout and not p.stderr, (p.stdout, p.stderr)
    return p.returncode


def run_case(name, script, oracle=None):
    f = work/(name+'.json')
    f.write_text(json.dumps(script))
    args = ['build','--project:'+name,'--command:fixed','--prompt:'+PROMPT,'--budget:0','--replay:'+str(f)]
    if oracle:
        path = work/(name+'.oracle')
        path.write_text(json.dumps(oracle))
        args.append('--oracle:'+str(path))
    r, rc, elapsed = cli(*args)
    run = r['run']
    with sqlite3.connect(f'file:{root}/control.sqlite?mode=ro', uri=True) as db:
        state, raw = db.execute('SELECT state,receipt FROM runs WHERE id=?',(run,)).fetchone()
        events = [(k,json.loads(d)) for k,d in db.execute(
            'SELECT kind,data FROM events WHERE run=? ORDER BY seq',(run,))]
        assert db.execute('SELECT count(*) FROM effects').fetchone() == (0,)
    assert state == r['status'] and (rc == 0) == (state == 'done')
    assert all(k != 'model_dispatched' for k,_ in events)
    checks = []
    for k,data in events:
        if k == 'checks_observed':
            checks.extend(data)
        if k == 'release_observed':
            checks.extend(data['plan']+data['oracle'])
    publication = root/'runs'/run/'published'
    assert bool(raw) == publication.exists() == (state == 'done')
    if raw:
        assert json.loads(raw) == r['receipt']
        assert sha((publication/'app.tar.gz').read_bytes()) == r['receipt']['archiveSha256']
    print(json.dumps(dict(case=name, exit=rc, status=state, wall_s=elapsed,
          replay_sha256=sha(f.read_bytes()), source_sha256=sha(script['code-app']['files'][0]['content'].encode()),
          stages=[k for k,_ in events], checks=[{k:c[k] for k in ('case','origin','phase','ok','exit',
          'expectedExit','observation') if k in c} for c in checks if c['case']!='ok'], publication=bool(raw),
          effects=0)), flush=True)
    return r, checks


def v21():
    for name,effect,actual in [('good','sys.exit(124)',124),('different','sys.exit(3)',3),
                               ('sleeper','time.sleep(30)','deadline')]:
        code = program(effect)
        path = work/'control.py'
        path.write_text(code)
        assert observe(path) == actual
        r, checks = run_case(name,fixture(code))
        stops = [c for c in checks if c['case'] == 'stop']
        assert stops and stops[0]['phase'] == 'candidate'
        if name == 'good' or (BASELINE and name == 'sleeper'):
            assert [c['phase'] for c in stops] == ['candidate','release']
            assert all(c['ok'] and c['exit'] == 124 for c in stops)
            assert r['status'] == 'done'
            dest = work/('export-'+name)
            cli('export','--run:'+r['run'],'--dest:'+str(dest))
            assert (dest/'source/main.py').read_text() == code and observe(dest, True) == actual
        else:
            assert r['status'] == 'failed' and not stops[0]['ok']
            assert 'reproduit' in r['events'][-1]['data']['message']
            if name == 'different':
                assert stops[0]['exit'] == 3
            else:
                assert stops[0]['exit'] is None and stops[0]['observation']['cause'] == 'expired'
        print('C02-E01', name, 'oracle', actual, 'NF', r['status'], flush=True)


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    root = work/'registry'
    ENV['HOME'] = tmp
    cli('init','--limit:0')
    v21()
