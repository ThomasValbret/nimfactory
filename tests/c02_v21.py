"""Real, offline NF2 runs. Oracle and replay files live outside the candidate mounts."""
import concurrent.futures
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
    task = PROMPT.replace('124', str(expected))
    if profile == 'desktop':
        task = f'Print ok and LF for ok. On --nf-smoke show a window and return {expected}.'
    plan = dict(title='Return value', intent=task, question='', entry=path, profile=profile,
                obligations=[task], work=[dict(name='app', paths=[path], dependencies=[], objective=task)],
                probes=[probe('ok', 0, 'ok\n'), probe('stop', expected)])
    files = dict(files=[dict(path=path, content=code)])
    # An unchanged repair must stop on the repeated candidate, never on a missing replay.
    return {'plan-0': plan, 'code-app': files, **{f'repair-{n}': files for n in range(1, 4)}}


def program(effect):
    return f'import sys,time\nif sys.argv[1]=="stop": {effect}\nprint("ok")\n'


def cli(*args, binary=NF):
    start = time.monotonic()
    p = sp.run([binary, *args, '--root:'+str(root)], cwd=work, env=ENV, capture_output=True, timeout=100)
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


def run_case(name, script, oracle=None, binary=NF):
    f = work/(name+'.json')
    f.write_text(json.dumps(script))
    args = ['build','--project:'+name,'--command:fixed','--prompt:'+script['plan-0']['intent'],'--budget:0','--replay:'+str(f)]
    if oracle:
        path = work/(name+'.oracle')
        path.write_text(json.dumps(oracle))
        args.append('--oracle:'+str(path))
    r, rc, elapsed = cli(*args, binary=binary)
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
          processes=[dict(stage=k,observation=d.get('observation', d)) for k,d in events
                     if k in ('build_observed','pack_observed','extract_observed')], effects=0)), flush=True)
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
            if BASELINE and '--reader' in sys.argv:
                reader = Path(sys.argv[sys.argv.index('--reader')+1]).resolve()
                for action in ('inspect','resume'):
                    seen,rc,_ = cli(action,'--run:'+r['run'], binary=reader)
                    assert rc == 0 and seen['receipt'] == r['receipt']
                target = work/('historic-'+name)
                out,rc,_ = cli('export','--run:'+r['run'],'--dest:'+str(target),binary=reader)
                assert rc == 0 and out['proofVersion'] is None and out['extraction']['cause']=='regular'
                assert (target/'source/main.py').read_text() == code
                print('C02-E05 C01 original',name,'inspect/resume/export, no retroactive proof',flush=True)
        else:
            assert r['status'] == 'failed' and not stops[0]['ok']
            assert 'reproduit' in r['events'][-1]['data']['message']
            if name == 'different':
                assert stops[0]['exit'] == 3
            else:
                assert stops[0]['exit'] is None and stops[0]['observation']['cause'] == 'expired'
        print('C02-E01', name, 'oracle', actual, 'NF', r['status'], flush=True)


def seal_control(r):
    # Re-open the authentic receipt in an isolated copy. Never edit the original.
    copy = work/'seal'
    copy.mkdir()
    with sqlite3.connect(root/'control.sqlite') as src, sqlite3.connect(copy/'control.sqlite') as dst:
        src.backup(dst)
    sp.run([NF.with_name('test_seal'),copy,r['run']],env=ENV,timeout=10,check=True)
    # Model an old terminal row only in the copy, without inventing process evidence.
    legacy = dict(r['receipt'])
    del legacy['proofVersion']
    legacy['proof'] = dict(generated=[dict(ok=True, phase='release', exit=125)], independent=[])
    with sqlite3.connect(copy/'control.sqlite') as db:
        db.execute('UPDATE runs SET receipt=? WHERE id=?',(json.dumps(legacy),r['run']))
    for action in ('inspect','resume'):
        p = sp.run([NF, action,'--run:'+r['run'],'--root:'+str(copy)],check=True,
                   env=ENV,capture_output=True,timeout=10)
        assert json.loads(p.stdout)['receipt'] == legacy
    dest = work/'old-export'
    p = sp.run([NF,'export','--run:'+r['run'],'--root:'+str(copy),'--dest:'+str(dest)],
               env=ENV,capture_output=True,timeout=10,check=True)
    assert json.loads(p.stdout)['proofVersion'] is None and observe(dest,True)==125
    with sqlite3.connect(copy/'control.sqlite') as db:
        assert db.execute('SELECT receipt FROM runs WHERE id=?',(r['run'],)).fetchone()[0]==json.dumps(legacy)
    print('C02-E05 synthetic legacy receipt unchanged after inspect, terminal resume and export',flush=True)


def race():
    barrier=work/'barrier'
    barrier.mkdir()
    def worker(tag):
        p=sp.run([NF.with_name('test_outcomes'),tag,barrier],cwd=work,env=ENV,
                 capture_output=True,timeout=15,check=True)
        return json.loads(p.stdout)
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        fs = [pool.submit(worker,t) for t in ('short','long')]
        deadline=time.monotonic()+1.8
        while not all((barrier/t).is_file() for t in ('short','long')):
            assert time.monotonic()<deadline, 'workers did not start'
            time.sleep(.01)
        (barrier/'go').touch()
        for f in fs:
            print(json.dumps(f.result()),flush=True)


def desktop():
    code = (Path(__file__).parent/'fixtures/c02_window.nim').read_text()
    script = fixture(code, 0, 'desktop')
    plan = script['plan-0']
    plan['probes']=[probe('ok',0,'ok\n'),dict(probe('--nf-smoke',0,'NF_UI_READY\n'),name='smoke')]
    r,checks=run_case('window',script)
    assert r['status']=='done', (r['events'][-1], checks[-1:])
    hosts = [c for c in checks if c['origin']=='host']
    assert [c['phase'] for c in hosts]==['candidate','release']
    assert all(c['observation']['cause']=='regular' and c['ok'] for c in hosts)
    print('C02-E04 compiled GTK window, mapped candidate and extracted launch, tar and extraction OK',flush=True)
    # A wrapper error must not satisfy a nonzero smoke contract.
    bad = fixture('import std/os\nif paramStr(1)=="--nf-smoke": quit(2)\necho "ok"\n',2,'desktop')
    bad['plan-0']['probes']=[probe('ok',0,'ok\n'),dict(probe('--nf-smoke',2),name='smoke')]
    r,checks=run_case('ambiguous',bad)
    assert r['status']=='blocked' and not any(e['kind']=='repairing' for e in r['events'])
    assert checks[-1]['observation']['cause']=='indeterminate' and not checks[-1]['ok']
    print('C02-E04 nonzero graphical wrapper inconclusive, no automatic repair',flush=True)


def extra():
    desktop()
    race()
    # Candidate runs /src/main.py, while the actual extracted launcher starts
    # /src/source/main.py. The independent probe alone exercises this branch.
    change = program('sys.exit(124)').replace('print("ok")',
        'if sys.argv[1]=="package" and "/source/" in __file__: time.sleep(30)\n'
        'if sys.argv[1]=="package": sys.exit(124)\nprint("ok")')
    r, checks = run_case('package', fixture(change), [probe('package',124)])
    pkg = [c for c in checks if c['case']=='package']
    assert [c['ok'] for c in pkg] == [True,False]
    assert pkg[0]['origin'] == pkg[1]['origin'] == 'oracle'
    assert pkg[1]['phase']=='release' and pkg[1]['observation']['cause']=='expired'
    assert r['status']=='blocked' and 'receipt' not in r
    print('C02-E02 extracted interpreter, independent timeout, no promotion',flush=True)

    for profile,code in [('python',program('sys.exit(125)')),
                          ('nim','import std/os\nif paramStr(1) == "stop": quit(125)\necho "ok"\n')]:
        script=fixture(code,125,profile)
        script['plan-0']['probes'].append(probe('other',0,'ok\n'))
        r, checks = run_case(profile,script,[probe('stop',125)])
        assert r['status']=='done'
        stops=[c for c in checks if c['case']=='stop']
        assert len(stops)==4 and all(c['observation']['cause']=='regular' and c['exit']==125 for c in stops)
        assert r['receipt']['proofVersion']==1
        if profile == 'python':
            seal_control(r)
        for key in ('compiled','pack','extract'):
            p=r['receipt']['proof'][key]
            assert p['cause']=='regular' and p['exit']==0 and p['cleaned']
        dest=work/('out-'+profile)
        export,_,_=cli('export','--run:'+r['run'],'--dest:'+str(dest))
        assert export['extraction']['cause']=='regular' and observe(dest,True)==125
        print('C02-E03',profile,'exit 125 plan+oracle, candidate+release, export OK',flush=True)

    script = fixture(program('sys.stdout.buffer.write(bytes([255,0,32,10])); sys.exit(2)'), 2)
    script['plan-0']['intent'] = 'Print ok and LF for ok. For stop write FF00200A and exit 2.'
    script['plan-0']['obligations'] = [script['plan-0']['intent']]
    script['plan-0']['work'][0]['objective'] = script['plan-0']['intent']
    script['plan-0']['probes'][1]['steps'][0]['stdoutHex'] = 'FF00200A'
    r,checks=run_case('rawbytes',script)
    stops = [c for c in checks if c['case']=='stop']
    assert r['status']=='done' and len(stops)==2
    assert all(c['stdoutHex']==c['expectedHex']=='FF00200A' and c['exit']==2 for c in stops)
    print('C02-R10 raw hex previews, JSON and exact comparisons preserved',flush=True)

    r,_=run_case('missing', fixture(program('sys.exit(124)')),binary=NF.with_name('nf-no-bwrap'))
    assert r['status']=='blocked' and not any(e['kind']=='repairing' for e in r['events'])
    compilation=next(e['data'] for e in r['events'] if e['kind']=='build_observed')
    assert compilation['observation']['cause']=='infrastructure' and compilation['exit'] is None
    resumed,rc,_=cli('resume','--run:'+r['run'])
    assert rc==0 and resumed['status']=='done' and resumed['events'][:len(r['events'])]==r['events']
    attempts=[e['data']['observation']['cause'] for e in resumed['events'] if e['kind']=='build_observed']
    assert attempts==['infrastructure','regular'] and resumed['receipt']['proof']['compiled']['cause']=='regular'
    print('C02-R07 missing launcher variant blocked without repair',flush=True)
    print('C02-E06 real resume rebuilt, retained infrastructure failure, fresh proofs only',flush=True)

    r,checks=run_case('falsecode',fixture(program('sys.exit(124)').replace('sys.exit(124)',
        'sys.stdout.write("X"*262145); sys.exit(125)'),125))
    c=next(c for c in checks if c['case']=='stop')
    assert r['status']=='failed' and not c['ok'] and c['exit']==125 and c['observation']['stdout']['truncated']
    assert cli('budget')[0]==dict(sends=0,spentMicroUsd='0',reservedMicroUsd='0',input=0,cached=0,output=0)
    print('C02-R09 overflow exit 125 failed, ledger zero',flush=True)


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    root = work/'registry'
    ENV['HOME'] = tmp
    cli('init','--limit:0')
    v21()
    if not BASELINE:
        extra()
