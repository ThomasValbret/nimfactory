#!/usr/bin/env python3
"""Browser acceptance for P1.3, on an explicitly disposable empty project.

STUDIO_URL, PROJECT_ID, COMPOSER_DISPOSABLE=1 required. Writes the test graph
via the real Studio command service; never runs a workflow or calls a provider.
Requires Playwright Chromium (same tooling as other Studio browser tests).
"""
import os
import json
from pathlib import Path
from playwright.sync_api import sync_playwright

def main():
    assert os.environ.get("COMPOSER_DISPOSABLE") == "1", "Use a disposable project"
    base = os.environ["STUDIO_URL"].rstrip("/")
    pid = os.environ["PROJECT_ID"]
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page(viewport={"width": 1600, "height": 1000})
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        snap = page.request.get(base+"/api/snapshot", params={"project_id":pid})
        assert snap.ok
        data = snap.json()
        assert data.get("project_id") == pid
        assert not data.get("workflow_draft",{}).get("nodes")
        assert not data.get("typed_recipe",{}).get("nodes")
        assert data.get("current_plan_version") == 0
        page.goto(base+"/", wait_until="domcontentloaded")
        page.wait_for_function("(pid)=>document.getElementById('project-name')?.textContent===pid", arg=pid)
        page.locator("[data-action='mode'][data-mode='Compositeur']").click()
        for kind in ("prep","coder","verify","decision"):
            page.locator(f"[data-action='composer_add'][data-kind='{kind}']").click()
        for src,dst in (("prep-1","coder-1"),("coder-1","verify-1"),("verify-1","decision-1")):
            page.locator(f"[data-action='composer_out'][data-node='{src}']").click()
            page.locator(f"[data-action='composer_in'][data-node='{dst}']").click()
        page.locator("[data-action='composer_select'][data-node='coder-1']").click()
        page.locator("#composer-title").fill("Code fixture")
        page.locator("#composer-goal").fill("Implement fixture")
        page.locator("#composer-config").fill(json.dumps({"mandate":{"execution_mode":"tooled"},"limits":{"max_steps":4}}))
        page.locator("[data-action='composer_apply']").click()
        page.locator("[data-action='composer_nudge'][data-dir='down']").click()
        page.locator(".composer-toolbar [data-action='save_workflow_draft']").click()
        page.get_by_text("VALIDÉ PAR LE MOTEUR", exact=True).wait_for(timeout=30000)
        page.locator("#theme-picker").select_option("forge")
        out = Path(os.environ.get("OUT_DIR","build/composer-browser"))
        out.mkdir(parents=True,exist_ok=True)
        page.screenshot(path=str(out/"forge-composer.png"),full_page=True)
        saved = page.request.get(base+"/api/snapshot",params={"project_id":pid}).json()["workflow_draft"]
        assert saved["composer_layout"]["coder-1"]["y"] > 32
        assert saved["nodes"][1]["mandate"]["goal"] == "Implement fixture"
        page.locator(".composer-toolbar [data-action='publish_workflow_draft']").click()
        page.wait_for_function("""async pid=>{const r=await fetch('/api/snapshot?project_id='+encodeURIComponent(pid));const j=await r.json();return j.workflow_draft?.published===true}""",arg=pid,timeout=30000)
        recipe = page.request.get(base+"/api/snapshot",params={"project_id":pid}).json()["typed_recipe"]
        assert "composer_layout" not in recipe
        assert len(recipe["nodes"]) == 4
        assert recipe["nodes"][1]["limits"]["max_steps"] == 4
        assert not errors,errors
        browser.close()
    print("M12_COMPOSER_BROWSER_OK")

if __name__ == "__main__":
    main()
