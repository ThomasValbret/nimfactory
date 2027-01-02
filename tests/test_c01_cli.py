"""Offline admission against real nf. Rejections must precede any new run or effect."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

BIN = Path(sys.argv[1]).resolve()


def nf(*args, expected=0):
    p = subprocess.run([BIN, *args, f"--root:{root}"], capture_output=True, timeout=30,
                       env={"PATH":"/usr/bin:/bin", "LANG":"C.UTF-8", "HOME":str(tmp)})
    assert p.returncode == expected, (args, p.returncode, p.stderr, p.stdout[-300:])
    return p.stderr.decode() if expected == 2 else json.loads(p.stdout)


def counts():
    return [db.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
            for table in ("runs", "events", "effects")]


def refused(*args, diagnostic="Provenance"):
    before = counts()
    reason = nf(*args, expected=2)
    assert diagnostic in reason and "BETA_ONLY" not in reason, reason
    assert counts() == before and not before[2]
    assert not db.execute("SELECT 1 FROM events WHERE kind='model_dispatched'").fetchall()


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def request(run):
    return json.loads(db.execute("SELECT request FROM runs WHERE id=?", (run,)).fetchone()[0])


with tempfile.TemporaryDirectory() as work:
    tmp = Path(work)
    root = tmp / "state"
    nf("init", "--limit:0")
    db = sqlite3.connect(root / "control.sqlite")
    ext = tmp / "external"
    ext.mkdir()
    original = ext / "existing.txt"
    original.write_text("external")
    template = dict(title="Echo", intent="Echo", profile="python", entry="app.py",
                    obligations=["Echo"], question="",
                    work=[dict(name="app", paths=["app.py"], dependencies=[], objective="Echo")],
                    probes=[dict(name="one", steps=[dict(args=[], stdinText="ok", stdinHex="",
                                stdoutText="ok", stderrText="", exit=0)])])
    script = tmp / "fixture.json"
    script.write_text(json.dumps({"plan-0":template, "code-app":{"files":[
        dict(path="app.py", content="import sys\nprint(sys.stdin.read(),end='')\n")]}}))
    replay = f"--replay:{script}"
    opts = ["build", "--project:alpha", "--prompt:echo", replay]
    first = nf(*opts, "--command:first")
    a = first["run"]
    assert first["status"] == "done" and nf(*opts, "--command:first") == first
    beta = nf("build", "--project:beta", "--prompt:beta", replay)["run"]
    published = root / "runs" / a / "published"
    previous = {p:sha(p) for p in published.rglob("*") if p.is_file()}
    print("C01-A01 replay, same command and same receipt OK")

    # Poison the body. An attempt to decode it on any rejected reference would
    # produce a JSON error instead of the mandatory provenance diagnostic.
    with db:
        db.execute("INSERT INTO studio_drafts_v1 VALUES('bad','beta',?,2,'!BETA_ONLY')", (beta,))
        db.execute("INSERT INTO studio_drafts_v1 VALUES('a1','alpha',?,2,'!OLD')", (a,))
    for flags in (["--draft:bad", "--revision:2"], ["--draft:a1", "--revision:1"]):
        refused("build", "--project:alpha", "--run:"+a, *flags, replay)
        refused("build", "--project:alpha", "--run:"+a, *flags, "--draft-plan:yes", replay)
        refused("amend", "--project:alpha", "--run:"+a, *flags)
    for action in ("build","amend","export","pause","cancel","resume"):
        refused(action, "--project:alpha", "--run:"+beta, "--prompt:X")
    print("C01-A02 owner, command target and stale revision refused before decoding OK")

    legacy = root / "drafts" / "old"
    legacy.mkdir(parents=True)
    data = legacy / "app.py"
    data.write_text("BETA_ONLY")
    alias = tmp / "alias"
    alias.symlink_to(legacy, target_is_directory=True)
    old_plan = root / "workflows" / "old.json"
    old_plan.parent.mkdir()
    old_plan.write_text("BETA_ONLY")
    # Linux IN_OPEN records even a read which would have been discarded before INSERT.
    libc = ctypes.CDLL(None)
    fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
    assert fd >= 0
    nested = tmp / "outer" / "other-state"
    (nested / "drafts").mkdir(parents=True)
    (nested / "control.sqlite").touch()
    protected = nested / "drafts" / "nested.py"
    protected.write_text("BETA_ONLY")
    for path in (data, old_plan, protected):
        assert libc.inotify_add_watch(fd, os.fsencode(path), 0x20) >= 0
    for path in (legacy, alias, nested.parent, root / "drafts", root / "runs" / beta / "published" / "source"):
        refused(*opts, "--import:"+str(path), diagnostic="Chemin interne")
    for option in ("workflow", "oracle", "replay", "prompt-file"):
        refused(*opts, f"--{option}:{old_plan}", diagnostic="Chemin interne")
    refused("export", "--run:"+a, "--dest:"+str(alias / "out"), diagnostic="Chemin interne")
    try:
        assert not os.read(fd, 4096), "legacy content opened"
    except BlockingIOError:
        pass
    assert data.read_text() == old_plan.read_text() == "BETA_ONLY"
    assert os.read(fd,4096), "inotify control"
    os.close(fd)
    print("C01-A03 legacy folders, aliases and manifests refused, no opens or effects OK")

    plan = tmp / "plan.json"
    plan.write_text(json.dumps(template))
    second = nf(*opts, "--command:external", "--import:"+str(ext), "--workflow:"+str(plan))
    a2 = second["run"]
    assert second["status"] == "done" and original.read_text() == "external"
    assert request(a2)["base"] == [dict(path="existing.txt",content="external")]
    assert request(a2)["workflow"] == template
    print("C01-A04 explicit external source and plan, unchanged input OK")
    for run in (a, a2):
        refused("build", "--project:alpha", "--run:"+run, "--draft:a1", "--revision:2", replay)
    amended = nf("amend", "--project:alpha", "--run:"+a2, "--prompt:echo again")
    assert amended["status"] == "done"
    assert {f["path"] for f in request(amended["run"])["base"]} == {"app.py","existing.txt"}
    assert previous and all(sha(p) == value for p, value in previous.items())
    assert nf("budget")["sends"] == counts()[-1] == 0
    needs = tmp / "clarify.json"
    needs.write_text(json.dumps({"plan-0":dict(template, question="Unit?", work=[], probes=[])}))
    query = nf("build","--project:units","--prompt:Convert","--replay:"+str(needs),expected=3)
    assert query["status"] == "needs_input"
    answered = nf("amend","--run:"+query["run"],"--prompt:meters",replay)
    assert answered["status"] == "done"
    assert request(answered["run"])["prompt"] == "Convert\nRéponse de l'utilisateur : meters"
    assert counts()[-1] == 0
    print("C01-A05 other version and stale base refused, valid amend and previous release intact OK")
    db.close()
