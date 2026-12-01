#!/usr/bin/env python3
"""Independent oracle for M8 transfer mission C (unknown JS multi-file).
Outside the builder tree. Exact stdout contract: one line "3 2 1".
"""
from __future__ import annotations
import json, subprocess, sys, tempfile, pathlib

def find_entrypoint(tree: pathlib.Path):
    cands = [
        tree / "cli.js",
        tree / "line_merge.js",
        tree / "bin" / "line_merge.js",
        tree / "src" / "cli.js",
        tree / "src" / "main.js",
        tree / "src" / "line_merge.js",
        tree / "index.js",
    ]
    for c in cands:
        if c.is_file():
            return c
    # fallback: any .js mentioning process.argv at top level
    for p in sorted(tree.rglob("*.js")):
        if "node_modules" in p.parts or "test" in p.parts:
            continue
        try:
            text = p.read_text(encoding="utf-8", errors="ignore")
        except Exception:
            continue
        if "process.argv" in text and ("require(" in text or "import " in text or "fs." in text):
            return p
    return None

def main() -> int:
    tree = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    checks = []
    entry = find_entrypoint(tree)
    checks.append({"name": "entrypoint_present", "ok": entry is not None, "path": str(entry) if entry else ""})

    # Multi-file: at least one non-entry .js helper under src/ or lib/
    helpers = []
    for p in tree.rglob("*.js"):
        if "node_modules" in p.parts:
            continue
        if entry is not None and p.resolve() == entry.resolve():
            continue
        if p.parent.name in ("src", "lib", "utils") or "src" in p.parts or "lib" in p.parts:
            helpers.append(p.relative_to(tree).as_posix())
    checks.append({"name": "helper_module_present", "ok": len(helpers) >= 1, "helpers": helpers})

    tests_present = any(
        (tree / p).exists()
        for p in ["test", "tests", "test/test_line_merge.js", "tests/test_line_merge.js"]
    ) or any(True for _ in tree.glob("test*/**/*.{js,mjs,cjs}")) or any(
        True for _ in tree.glob("**/test*.js")
    )
    # broaden: any test* directory or file
    if not tests_present:
        tests_present = any(p.is_dir() and p.name.startswith("test") for p in tree.iterdir()) or any(
            "test" in p.name.lower() for p in tree.rglob("*.js") if "node_modules" not in p.parts
        )
    checks.append({"name": "tests_present", "ok": bool(tests_present)})

    readme = (tree / "README.md").is_file()
    checks.append({"name": "readme_present", "ok": readme})

    runs = False
    stdout_ok = False
    observed = ""
    if entry is not None:
        with tempfile.TemporaryDirectory() as td:
            left = pathlib.Path(td) / "left.txt"
            right = pathlib.Path(td) / "right.txt"
            left.write_text("alpha\n\nbeta\nshared\n", encoding="utf-8")
            right.write_text("shared\ngamma\n", encoding="utf-8")
            try:
                cp = subprocess.run(
                    ["node", str(entry), str(left), str(right)],
                    cwd=str(tree), capture_output=True, text=True, timeout=15)
                observed = (cp.stdout or "").strip()
                runs = cp.returncode == 0
                stdout_ok = observed == "3 2 1"
            except Exception as e:
                observed = f"error:{e}"
    checks.append({"name": "program_runs", "ok": runs, "stdout": observed, "stderr_hint": ""})
    checks.append({"name": "stdout_exact_3_2_1", "ok": stdout_ok, "stdout": observed})

    files = sorted(
        p.relative_to(tree).as_posix()
        for p in tree.rglob("*")
        if p.is_file() and "node_modules" not in p.parts and ".git" not in p.parts
    )
    checks.append({"name": "tree_multi_file", "ok": len(files) >= 3, "files": files})

    ok = all(c["ok"] for c in checks)
    print(json.dumps({"ok": ok, "mission": "m8_transfer_c_line_merge_js", "checks": checks}, indent=2))
    return 0 if ok else 2

if __name__ == "__main__":
    raise SystemExit(main())
