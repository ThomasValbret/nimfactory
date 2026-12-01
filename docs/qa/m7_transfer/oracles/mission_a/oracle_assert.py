#!/usr/bin/env python3
"""Independent oracle for M7 transfer mission A (empty cwd / multi-file).
Outside the builder tree. Exact stdout contract: one line "LEFT RIGHT SHARED".
"""
from __future__ import annotations
import json, os, subprocess, sys, tempfile, pathlib

def main() -> int:
    tree = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    checks = []
    # Required multi-file layout
    main_py = None
    for cand in [tree / "pair_diff.py", tree / "src" / "pair_diff.py", tree / "src" / "main.py"]:
        if cand.is_file():
            main_py = cand
            break
    checks.append({"name": "entrypoint_present", "ok": main_py is not None, "path": str(main_py) if main_py else ""})
    tests_present = any((tree / p).exists() for p in [
        "tests/test_pair_diff.py", "test_pair_diff.py", "tests/test_main.py"])
    checks.append({"name": "tests_present", "ok": tests_present})
    readme = (tree / "README.md").is_file()
    checks.append({"name": "readme_present", "ok": readme})

    runs = False
    stdout_ok = False
    observed = ""
    if main_py is not None:
        with tempfile.TemporaryDirectory() as td:
            left = pathlib.Path(td) / "left.txt"
            right = pathlib.Path(td) / "right.txt"
            left.write_text("a\nb\nc\nshared\n", encoding="utf-8")
            right.write_text("shared\nx\ny\n", encoding="utf-8")
            try:
                cp = subprocess.run(
                    [sys.executable, str(main_py), str(left), str(right)],
                    cwd=str(tree), capture_output=True, text=True, timeout=10)
                observed = (cp.stdout or "").strip()
                runs = cp.returncode == 0
                # Exact contract: three integers on one line: lines_left lines_right shared_lines
                # left=4, right=3, shared=1
                stdout_ok = observed == "4 3 1"
            except Exception as e:
                observed = f"error:{e}"
    checks.append({"name": "program_runs", "ok": runs, "stdout": observed})
    checks.append({"name": "stdout_exact_4_3_1", "ok": stdout_ok, "stdout": observed})

    # Whole-tree fingerprint presence (non-empty delivered tree)
    files = sorted(p.relative_to(tree).as_posix() for p in tree.rglob("*")
                   if p.is_file() and ".git" not in p.parts and "__pycache__" not in p.parts)
    checks.append({"name": "tree_non_empty", "ok": len(files) >= 2, "files": files})

    ok = all(c["ok"] for c in checks)
    print(json.dumps({"ok": ok, "mission": "m7_transfer_a_pair_diff", "checks": checks}, indent=2))
    return 0 if ok else 2

if __name__ == "__main__":
    raise SystemExit(main())
