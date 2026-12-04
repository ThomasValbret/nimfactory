#!/usr/bin/env python3
"""Offline-browser acceptance against an already-running *production* Studio.

STUDIO_URL, PROJECT_ID, IDE_TEST_PATH (known UTF-8 source file), IDE_TEST_QUERY
(literal present in it), OUT_DIR optional. No provider calls, no writes to project.
Requires existing Playwright Chromium tooling, like m10_lota_chromium_studio.py.
"""
import os
from pathlib import Path
from playwright.sync_api import sync_playwright

def main():
    base = os.environ["STUDIO_URL"].rstrip("/")
    pid = os.environ["PROJECT_ID"]
    path = os.environ["IDE_TEST_PATH"]
    query = os.environ["IDE_TEST_QUERY"]
    out = Path(os.environ.get("OUT_DIR", "build/ide-browser"))
    out.mkdir(parents=True, exist_ok=True)
    errors = []
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page(viewport={"width": 1440, "height": 900})
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto(base + "/", wait_until="domcontentloaded")
        page.wait_for_function(
            "(pid) => document.getElementById('project-name')?.textContent === pid", arg=pid
        )
        page.locator("[data-action='mode'][data-mode='IDE']").click()
        file_button = page.locator("[data-action='ide_open']").filter(has_text=Path(path).name)
        file_button.first.wait_for()
        page.locator("[data-action='ide_open']").evaluate_all(
            "(nodes, path) => {const e=nodes.find(x=>x.dataset.path===path);if(!e)throw Error('file missing');e.click();}", path
        )
        page.wait_for_selector("#ide-content")
        original = page.locator("#ide-content").input_value()
        assert query.lower() in original.lower()
        assert page.locator("#ide-content").get_attribute("readonly") is not None
        for theme in ("moss", "forge", "slate", "sand"):
            page.locator("#theme-picker").select_option(theme)
            assert page.locator("html").get_attribute("data-theme") == theme
            assert page.locator("#ide-content").input_value() == original
            page.screenshot(path=str(out / (theme + ".png")))
        page.locator("[data-action='ide_panel'][data-panel='search']").click()
        page.locator("#ide-search").fill(query)
        page.locator("[data-action='ide_search']").click()
        page.locator("[data-action='ide_hit']").first.wait_for()
        page.locator("[data-action='ide_hit']").evaluate_all(
            "(nodes,path)=>{const e=nodes.find(x=>x.dataset.path===path);if(!e)throw Error('search hit missing');e.click();}", path
        )
        page.wait_for_function("() => document.activeElement?.id === 'ide-content'")
        page.reload(wait_until="domcontentloaded")
        page.wait_for_function("() => document.documentElement.dataset.theme === 'sand'")
        assert not errors, errors
        browser.close()
    print("M12_IDE_BROWSER_OK", out)

if __name__ == "__main__":
    main()
