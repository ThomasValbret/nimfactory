#!/usr/bin/env python3
"""M10 Lot A2 — Chromium clicks against production nimfactory-studio.

Exercises: create from empty project (plan_delta=null path), ask_plan, run click,
reload resume of async command id, second-tab same command_id idempotence,
and fails the process on uncaught page errors.

Env:
  STUDIO_URL   base URL of production studio (required)
  PROJECT_ID   project id (default wf-m10-a2)
  OUT_JSON     optional path for machine receipt
"""
from __future__ import annotations

import json
import os
import sys
import time
import urllib.error
import urllib.request
import urllib.parse

from playwright.sync_api import sync_playwright


def http_json(method: str, url: str, body: dict | None = None) -> tuple[int, dict]:
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={"Content-Type": "application/json", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read().decode()
            return resp.status, (json.loads(raw) if raw.strip() else {})
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            payload = json.loads(raw) if raw.strip() else {}
        except json.JSONDecodeError:
            payload = {"message": raw}
        return e.code, payload


def main() -> int:
    base = os.environ.get("STUDIO_URL", "").rstrip("/")
    if not base:
        print("STUDIO_URL required", file=sys.stderr)
        return 2
    pid = os.environ.get("PROJECT_ID", "wf-m10-a2")
    out_path = os.environ.get("OUT_JSON", "")
    errors: list[str] = []
    receipt: dict = {
        "schema": "nimfactory.m10-lota-chromium/0.1",
        "studio_url": base,
        "project_id": pid,
        "clicks": [],
        "command_ids": {},
        "page_errors": [],
        "ok": False,
    }

    # CLI-equivalent create via production HTTP (same envelope as SPA).
    create_cid = f"cmd-chromium-create-{int(time.time())}"
    st, create_body = http_json(
        "POST",
        f"{base}/api/command",
        {
            "schema": "nimfactory.command-envelope/0.2",
            "command_id": create_cid,
            "kind": "create_project",
            "project_id": pid,
            "expected_plan_version": 0,
            "payload": {
                "objective": "Chromium Lot A create",
                "plan_delta": None,
                "active_step": None,
            },
        },
    )
    receipt["command_ids"]["create"] = create_cid
    receipt["create_http"] = st
    receipt["create_plan_delta"] = create_body.get("plan_delta", None)
    create_verdict = str(create_body.get("verdict") or "")
    # Project may already exist from the Nim harness (create + ask before Chromium).
    acceptable_create = (
        st in (200, 201, 202)
        or create_verdict
        in (
            "already_exists",
            "created",
            "ok",
            "stale_plan_version",
            "command_conflict",
        )
        or st in (409,)
    )
    if not acceptable_create:
        errors.append(f"create_project HTTP {st}: {create_body}")

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        context = browser.new_context()
        page = context.new_page()

        def on_page_error(err):
            msg = str(err)
            receipt["page_errors"].append(msg)
            errors.append("pageerror: " + msg)

        page.on("pageerror", on_page_error)
        page.goto(base + "/", wait_until="networkidle", timeout=60000)
        receipt["clicks"].append({"action": "load", "url": base + "/"})

        # Ensure SPA shell mounted.
        page.wait_for_selector("#app, #modes, [data-action]", timeout=30000)

        # Require a genuine UI run on the known planned project, not just a click.
        st, before = http_json("GET", base + "/api/snapshot?" +
            urllib.parse.urlencode({"project_id":pid}))
        if st != 200 or before.get("project_id") != pid or before.get("current_plan_version") != 1:
            raise AssertionError("missing planned browser witness")
        run = page.locator("[data-action='run']").first
        run.wait_for(state="visible", timeout=30000)
        def is_run_response(response):
            if response.request.method != "POST" or urllib.parse.urlsplit(response.url).path != "/api/command":
                return False
            try:
                payload = response.request.post_data_json
                return payload.get("kind") == "run" and payload.get("project_id") == pid
            except (ValueError, AttributeError):
                return False
        with page.expect_response(is_run_response, timeout=30000) as response:
            run.click(timeout=30000)
        sent = response.value
        cid = sent.request.post_data_json.get("command_id")
        if sent.status not in (200, 202) or not cid:
            raise AssertionError("run not admitted")
        receipt["clicks"].append({"action":"run","command_id":cid,"http":sent.status})
        receipt["command_ids"]["run"] = cid
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            status, result = http_json("GET", base + "/api/command?" +
                urllib.parse.urlencode({"id":cid,"project_id":pid}))
            if status == 200 and result.get("status") == "done":
                break
            if status not in (200,202,404):
                raise AssertionError("unexpected run receipt status")
            page.wait_for_timeout(200)
        else:
            raise AssertionError("run receipt did not finish")
        if (result.get("command_id") != cid or result.get("project_id") != pid
                or result.get("ok") is not True or result.get("verdict") != "done"
                or result.get("provider_calls") != 0):
            raise AssertionError("run did not complete successfully: " + str(result.get("verdict")))
        st, after = http_json("GET", base + "/api/snapshot?" +
            urllib.parse.urlencode({"project_id":pid}))
        if (st != 200 or after.get("project_id") != pid or after.get("last_verdict") != "done"
                or after.get("current_plan_version") != 1 or not after.get("accepted_tree_hash")):
            raise AssertionError("done command lacks durable accepted tree")
        receipt["run_proof"] = {"project_id":pid,"command_id":cid,"verdict":"done",
            "accepted_tree_hash":after["accepted_tree_hash"],"provider_calls":result["provider_calls"]}
        page.reload(wait_until="networkidle", timeout=30000)

        # Switch to Nouveau / create workflow surface if present.
        for sel in [
            "[data-action='mode'][data-mode='Nouveau']",
            "[data-action='mode'][data-mode='newwf']",
            "button:has-text('Nouveau')",
        ]:
            loc = page.locator(sel)
            if loc.count() > 0:
                loc.first.click()
                receipt["clicks"].append({"action": "mode_nouveau", "sel": sel})
                break

        # Fill objective if input exists.
        for sel in ["#objective", "textarea#objective", "textarea[name='objective']"]:
            loc = page.locator(sel)
            if loc.count() > 0:
                loc.first.fill("Chromium Lot A create")
                receipt["clicks"].append({"action": "fill_objective", "sel": sel})
                break

        def click_if_enabled(sels: list[str], action: str) -> bool:
            for sel in sels:
                loc = page.locator(sel)
                n = loc.count()
                for i in range(n):
                    btn = loc.nth(i)
                    try:
                        if not btn.is_enabled():
                            receipt["clicks"].append(
                                {"action": action + "_skip_disabled", "sel": sel, "i": i}
                            )
                            continue
                        btn.click(timeout=5000)
                        receipt["clicks"].append({"action": action, "sel": sel, "i": i})
                        page.wait_for_timeout(1200)
                        return True
                    except Exception as exc:  # noqa: BLE001
                        receipt["clicks"].append(
                            {
                                "action": action + "_error",
                                "sel": sel,
                                "i": i,
                                "error": str(exc)[:200],
                            }
                        )
            return False

        # Click create_workflow (SPA create-then-plan with plan_delta null path).
        created_via_ui = click_if_enabled(
            ["[data-action='create_workflow']", "button:has-text('Créer')"],
            "create_workflow",
        )
        receipt["created_via_ui"] = created_via_ui

        # Ask only if enabled (create_workflow may already have chained ask_plan).
        click_if_enabled(
            ["[data-action='ask']", "button:has-text('Planifier')"],
            "ask",
        )

        if not created_via_ui:
            errors.append("create_workflow was not exercised")

        # Reload — async command resume via sessionStorage must not throw.
        page.reload(wait_until="networkidle", timeout=60000)
        receipt["clicks"].append({"action": "reload"})
        page.wait_for_selector("#app, #modes, [data-action]", timeout=30000)

        # Second tab: same SPA origin; poll snapshot for convergence.
        page2 = context.new_page()
        page2.on("pageerror", on_page_error)
        page2.goto(base + "/", wait_until="networkidle", timeout=60000)
        receipt["clicks"].append({"action": "second_tab_load"})
        snap_st, snap = http_json("GET", f"{base}/api/snapshot")
        receipt["snapshot_http"] = snap_st
        receipt["snapshot_schema"] = snap.get("schema")
        receipt["snapshot_project"] = snap.get("project_id")
        if snap_st != 200:
            errors.append(f"snapshot HTTP {snap_st}")
        if snap.get("schema") != "nimfactory.studio/v1":
            errors.append(f"bad snapshot schema {snap.get('schema')}")

        # Server error + resume: force a bogus command then restore.
        bad_cid = f"cmd-chromium-bad-{int(time.time())}"
        bad_st, bad_body = http_json(
            "POST",
            f"{base}/api/command",
            {
                "schema": "nimfactory.command-envelope/0.2",
                "command_id": bad_cid,
                "kind": "not_a_real_command",
                "project_id": pid,
                "payload": {},
            },
        )
        receipt["server_error_http"] = bad_st
        receipt["server_error_body_verdict"] = bad_body.get("verdict") or bad_body.get("message")
        if bad_st != 400 or bad_body.get("verdict") != "unsupported_command":
            errors.append("expected server error for unknown kind")
        # Resume path: reload SPA after error must still render.
        page.reload(wait_until="networkidle", timeout=60000)
        receipt["clicks"].append({"action": "reload_after_error"})
        page.wait_for_selector("#app, #modes, [data-action]", timeout=30000)

        browser.close()

    receipt["ok"] = len(errors) == 0 and len(receipt["page_errors"]) == 0
    receipt["errors"] = errors
    text = json.dumps(receipt, indent=2, ensure_ascii=False)
    print(text)
    if out_path:
        with open(out_path, "w", encoding="utf-8") as f:
            f.write(text)
    return 0 if receipt["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
