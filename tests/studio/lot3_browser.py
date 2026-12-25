"""Loopback, real SQLite and Chromium. Never submits a provider command."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import json
import os
from pathlib import Path
import socket
import sqlite3
import subprocess
import tempfile
import time
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, urlopen

from playwright.sync_api import sync_playwright, expect


def run(base, db):
    def request(path, data=None, prefer=False):
        headers = {"Content-Type": "application/json"}
        if prefer:
            headers["Prefer"] = "return=minimal, respond-async"
        with urlopen(Request(base + path, json.dumps(data).encode() if data else None,
                             headers), timeout=10) as response:
            return response.status, json.load(response)

    def envelope(kind, cid):
        return dict(project_id="lot3", command_id=cid, kind=kind, payload={})

    def read(cid):
        return request("/api/command?project_id=lot3&id=" + cid)[1]

    for _ in range(100):
        try:
            request("/api/snapshot")
            break
        except OSError:
            time.sleep(.05)
    create = envelope("create_project", "seed")
    create["payload"]["objective"] = "Offline"
    assert request("/api/command", create)[0] == 200
    # A receipt reader may hit SQLite's busy timeout. Keep the event loop
    # available even while an exclusive lock holds the reader back.
    with ThreadPoolExecutor(max_workers=1) as pool:
        with closing(sqlite3.connect(db)) as con:
            con.execute("pragma locking_mode=exclusive")
            con.execute("begin exclusive")
            waiting = pool.submit(read, "seed")
            time.sleep(.2)
            with urlopen(base + "/studio.css", timeout=2) as css:
                assert css.status == 200 and not waiting.done()
        assert waiting.result(timeout=5)["status"] == "done"
    with sqlite3.connect(db) as con:
        doc = json.loads(con.execute("select state_json from nf_runs where run_id='project:lot3'").fetchone()[0])
        doc.update(current_plan_version=1, next_action="step", steps=[
            dict(id="x", title="Measured", status="pending"), dict(id="y", title="Unmeasured", status="pending")],
            usage_by_task={"x": {"coder": dict(calls=1, prompt_tokens=1, completion_tokens=2,
                                              cost_microusd="987", accounting_kind="reported")}})
        con.execute("update nf_runs set state_json=? where run_id='project:lot3'", (json.dumps(doc),))

    # Assert responsiveness by event order, not by an arbitrary latency threshold.
    env = envelope("inspect_candidate", "slow")
    assert request("/api/command", env, True)[0] == 202, "long command blocked the accept loop"
    assert request("/api/snapshot")[0] == 200
    assert request("/api/command", env, True)[0] == 202
    assert read("slow")["status"] == "active"
    for _ in range(100):
        if read("slow")["status"] == "done":
            break
        time.sleep(.05)
    assert read("slow")["status"] == "done"
    assert request("/api/command", env, True)[1]["replayed"]

    # Stop while the engine owns both leases. The first step must reach its
    # boundary with its proof intact, leaving step two untouched until resume.
    source = db.parent / "boundary-src"
    source.mkdir()
    (source / "hello.py").write_text("print('ok')\n")
    checks = ["file_exists:hello.py", "command_case:" + json.dumps(dict(
        schema="nimfactory.command-case/0.1", argv=["python3","hello.py"],
        exit_code=0, timeout_ms=5000, stdout_exact="ok\n"))]
    steps = [dict(id=name, title=name, mandate_key=name, assigned_role="verifier", status="pending",
                  execution_mode="deterministic_verify", criteria=checks, depends_on=deps)
             for name, deps in [("first", []), ("second", ["first"])]]
    boundary = dict(doc, project_id="boundary", cwd=str(source), steps=steps,
                    mandates={s["id"]: {"goal":s["id"]} for s in steps},
                    plan_versions=[dict(version=1, summary="Offline", steps=steps,
                                        raw=dict(final_criteria=checks))], usage_by_task={})
    with sqlite3.connect(db) as con:
        con.execute("insert into nf_runs(run_id,state_json) values('project:boundary',?)",
                    (json.dumps(boundary),))

    def command(kind):
        env = dict(envelope(kind, "boundary-" + kind), project_id="boundary",
                   payload=dict(cwd=str(source)), expected_plan_version=1)
        return request("/api/command", env, True)

    def done(kind):
        for _ in range(250):
            receipt = request("/api/command?project_id=boundary&id=boundary-" + kind)[1]
            if receipt["status"] == "done":
                return receipt
            time.sleep(.05)
        raise AssertionError("no receipt for " + kind)

    def snapshot():
        return request("/api/snapshot?project_id=boundary")[1]

    assert command("run")[0] == 202
    for _ in range(160):
        snap = snapshot()
        if snap["steps"][0]["status"] == "running":
            break
        time.sleep(.05)
    assert snap["steps"][0]["status"] == "running", snap["last_verdict"]
    assert command("pause")[0] == 202
    assert done("pause")["verdict"] == "pause_requested"
    snap = snapshot()
    assert snap["pause_requested"] and not snap["paused"]
    assert "resume" not in snap["capabilities"]["commands"]
    final = done("run")
    assert final["verdict"] == "paused" and final["provider_calls"] == 0, (final["verdict"], final.get("message"))
    snap = snapshot()
    assert snap["paused"] and not snap["pause_requested"]
    assert [s["status"] for s in snap["steps"]] == ["done", "pending"]
    assert snap["steps"][0]["accepted_tree_hash"]
    assert command("resume")[0] == 202
    resumed = done("resume")
    assert resumed["provider_calls"] == 0 and resumed["verdict"] == "done", (resumed["verdict"], resumed.get("message"))
    assert [s["status"] for s in snapshot()["steps"]] == ["done", "done"]

    with sync_playwright() as pw:
        browser = pw.chromium.launch(headless=True, executable_path=os.getenv("NF_CHROMIUM_BIN") or None)
        page = browser.new_page()
        page.set_default_timeout(12000)
        failures, posts, before, reads = [], [], [], []
        page.on("pageerror", lambda e: failures.append(str(e)))
        page.goto(base)
        expect(page.locator(".graph [data-step=x]")).to_contain_text("987 µUSD")
        expect(page.locator(".graph [data-step=y]")).to_contain_text("inconnu")
        lose = True

        def intercept(route):
            req = route.request
            if req.method == "POST":
                sent = req.post_data_json
                posts.append(sent)
                before.append(page.evaluate("JSON.stringify(sessionStorage)"))
                if sent["kind"] == "inspect_candidate":
                    response = route.fetch()
                    assert response.status == 202
                    return route.abort("failed")  # server accepted, browser received nothing
                return route.continue_()
            query = parse_qs(urlsplit(req.url).query)
            if query["id"][0] == posts[0]["command_id"]:
                reads.append(query)
                if lose:
                    if len(reads) == 1:
                        return route.fulfill(status=404, json={"verdict":"missing"})
                    return route.fulfill(status=200, json=dict(status="done", command_id=query["id"][0],
                                         project_id="foreign", command="inspect_candidate", message="FOREIGN"))
            return route.continue_()

        page.route("**/api/command*", intercept)
        page.locator("[data-action=inspect_candidate]").first.click()
        page.wait_for_function("() => document.querySelector('[data-pending-command]') !== null")
        cid = posts[0]["command_id"]
        assert cid in before[0] and "lot3" in before[0]
        page.locator("[data-action=pause]").first.click()
        expect(page.locator("#session-foot")).to_contain_text("En pause")
        assert posts[1]["command_id"] in before[1] and cid in before[1]
        page.reload()
        expect(page.locator("[data-pending-command]").first).to_contain_text(cid)
        page.wait_for_timeout(1700)
        assert len(reads) >= 2 and cid in page.evaluate("JSON.stringify(sessionStorage)")
        assert "FOREIGN" not in page.inner_text("body")
        lose = False
        expect(page.locator("[data-pending-command]")).to_have_count(0)
        expect(page.locator(".receipt").first).to_contain_text(cid)
        assert cid not in page.evaluate("JSON.stringify(sessionStorage)")
        assert [x["kind"] for x in posts] == ["inspect_candidate", "pause"]
        assert all(r["project_id"] == ["lot3"] for r in reads)
        # Refuse the dispatch if the tab cannot keep its recovery key.
        blocked = browser.new_page()
        blocked.set_default_timeout(12000)
        blocked.add_init_script("""{
            const write = Storage.prototype.setItem;
            Storage.prototype.setItem = function(key, value) {
                if (key === 'nf.studio.pending.v1') throw new DOMException('quota', 'QuotaExceededError');
                return write.call(this, key, value);
            };
        }""")
        denied_posts = []
        blocked.on("pageerror", lambda e: failures.append(str(e)))
        blocked.on("request", lambda r: denied_posts.append(r.url) if r.method == "POST" else None)
        blocked.goto(base)
        blocked.locator("[data-action=inspect_candidate]").first.click()
        expect(blocked.get_by_role("alert").filter(has_text="Commande non envoyée")).to_be_visible()
        expect(blocked.locator("[data-pending-command]")).to_have_count(0)
        assert not denied_posts, denied_posts
        blocked.close()
        # A previous server may have died after admission. The durable entry
        # is still active, but there is no corresponding worker in this process.
        orphan = dict(project_id="lot3", command_id="orphan", command="inspect_candidate")
        with sqlite3.connect(db) as con:
            con.execute("insert into nf_transitions(run_id,transition_id,transition_json) values(?,?,?)",
                        ("project:lot3", "project.cmd:orphan",
                         json.dumps(dict(orphan, status="active", payload={"text":"private"}, refinement="private"))))
        lost = read("orphan")
        assert lost["status"] == "active" and not lost["worker_tracked"]
        assert "payload" not in lost and "refinement" not in lost
        page.evaluate("row => sessionStorage.setItem('nf.studio.pending.v1', JSON.stringify([row]))", orphan)
        page.reload()
        orphan_panel = page.locator("[data-pending-command=orphan]")
        expect(orphan_panel).to_contain_text("Issue inconnue")
        detach = orphan_panel.locator("[data-action=detach_command]")
        page.once("dialog", lambda d: d.dismiss())
        detach.click()
        expect(orphan_panel).to_be_visible()
        page.once("dialog", lambda d: d.accept())
        detach.click()
        expect(orphan_panel).to_have_count(0)
        assert "orphan" not in page.evaluate("JSON.stringify(sessionStorage)")
        assert len(posts) == 2 and read("orphan")["status"] == "active"
        # A partial effect is never restored automatically. Cancel, then confirm
        # on a stale view and ensure the new journal is protected by identity.
        with sqlite3.connect(db) as con:
            doc["delivery_effect"] = dict(schema="nimfactory.delivery-effect/0.1",
                effect_id="proof1", project_id="lot3", phase="applying", operation="deliver",
                plan_version=1, recovery_version=1, applied_count=1)
            con.execute("update nf_runs set state_json=? where run_id='project:lot3'", (json.dumps(doc),))
        page.reload()
        restore = page.locator("[data-action=restore_delivery]").first
        expect(restore).to_be_visible()
        expect(page.locator("[data-action=reconcile_delivery]").first).to_be_visible()
        page.once("dialog", lambda d: d.dismiss())
        restore.click()
        assert len(posts) == 2

        def change_effect(dialog):
            doc["delivery_effect"]["effect_id"] = "proof2"
            with sqlite3.connect(db) as con:
                con.execute("update nf_runs set state_json=? where run_id='project:lot3'", (json.dumps(doc),))
            dialog.accept()

        page.once("dialog", change_effect)
        restore.click()
        expect(page.locator(".receipt").first).to_contain_text("stale_delivery_effect")
        assert posts[-1]["payload"]["expected_effect_id"] == "proof1"
        assert not failures, failures
        browser.close()
    print("LOT3_BROWSER_OK")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        db = Path(tmp) / "studio.sqlite"
        proc = subprocess.Popen([os.getenv("NF_STUDIO_BIN", "build/nimfactory-studio"),
            "--port", str(port), "--store", str(db), "--project-id", "lot3",
            "--cwd", tmp, "--route", "local"], env=dict(os.environ,
            NIMFACTORY_STUDIO_BIND="127.0.0.1", NIMFACTORY_DISABLE_KEYS_FILE="1",
            NIMFACTORY_STUDIO_DEMO_DELAY_MS="1200", NF_PROJECT_STEP_PAUSE_MS="2000"))
        try:
            run(f"http://127.0.0.1:{port}", db)
        finally:
            proc.terminate()
            proc.wait(timeout=10)
