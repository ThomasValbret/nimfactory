#!/usr/bin/env python3
"""Independent oracle for M7 transfer mission B (existing repo modification).
Requires formal_greeting(name) returning 'Hello, <Name>!' and main.py using it.
Whole delivered tree must keep package layout.
"""
from __future__ import annotations
import json, subprocess, sys, pathlib

def main() -> int:
    tree = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    checks = []
    greet = tree / "src" / "greet.py"
    main_py = tree / "main.py"
    checks.append({"name": "greet_py_present", "ok": greet.is_file()})
    checks.append({"name": "main_py_present", "ok": main_py.is_file()})

    body = greet.read_text(encoding="utf-8") if greet.is_file() else ""
    has_formal = "def formal_greeting" in body
    checks.append({"name": "formal_greeting_defined", "ok": has_formal})

    main_body = main_py.read_text(encoding="utf-8") if main_py.is_file() else ""
    uses_formal = "formal_greeting" in main_body
    checks.append({"name": "main_uses_formal_greeting", "ok": uses_formal})

    # greeting() may remain but formal must be the CLI path
    observed = ""
    runs = False
    exact = False
    if main_py.is_file():
        try:
            cp = subprocess.run(
                [sys.executable, str(main_py), "Ada"],
                cwd=str(tree), capture_output=True, text=True, timeout=10)
            observed = (cp.stdout or "").rstrip("\n")
            runs = cp.returncode == 0
            exact = observed == "Hello, Ada!"
        except Exception as e:
            observed = f"error:{e}"
    checks.append({"name": "program_runs", "ok": runs, "stdout": observed})
    checks.append({"name": "stdout_exact_Hello_Ada", "ok": exact, "stdout": observed})

    files = sorted(p.relative_to(tree).as_posix() for p in tree.rglob("*")
                   if p.is_file() and "__pycache__" not in p.parts)
    checks.append({"name": "whole_tree_listed", "ok": len(files) >= 3, "files": files})

    ok = all(c["ok"] for c in checks)
    print(json.dumps({"ok": ok, "mission": "m7_transfer_b_formal_greeting", "checks": checks}, indent=2))
    return 0 if ok else 2

if __name__ == "__main__":
    raise SystemExit(main())
