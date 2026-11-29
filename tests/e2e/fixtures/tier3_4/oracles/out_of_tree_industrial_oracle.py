#!/usr/bin/env python3
"""Out-of-tree target-project ckOracle for the industrial multi-workflow suite.

Independently verifies that schema ingestion, tax/pricing rules, and gateway CLI
integration produce deterministic totals without relying on builder self-reports.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path


def main() -> int:
    cand_raw = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("NIMFACTORY_CANDIDATE_DIR", "")
    if not cand_raw:
        print(json.dumps({"ok": False, "error": "candidate_dir_missing"}))
        return 2
    cand_dir = Path(cand_raw)
    gateway = cand_dir / "svc_gateway" / "gateway.py"
    if not gateway.is_file():
        print(json.dumps({"ok": False, "error": f"missing {gateway}"}))
        return 1

    sample_order = {
        "order_id": "ORD-2026-001",
        "items": [
            {"sku": "A1", "qty": 2, "unit_cents": 1500},
            {"sku": "B2", "qty": 1, "unit_cents": 2000},
        ],
        "tax_rate_pct": 20,
    }
    order_file = cand_dir / "_oracle_order.json"
    order_file.write_text(json.dumps(sample_order), encoding="utf-8")
    try:
        proc = subprocess.run(
            [sys.executable, str(gateway), str(order_file)],
            cwd=str(cand_dir),
            capture_output=True,
            text=True,
            timeout=10,
        )
        if proc.returncode != 0:
            print(json.dumps({"ok": False, "rc": proc.returncode, "stderr": proc.stderr}))
            return 1
        data = json.loads(proc.stdout)
        ok = (
            data.get("order_id") == "ORD-2026-001"
            and data.get("subtotal_cents") == 5000
            and data.get("tax_cents") == 1000
            and data.get("total_cents") == 6000
        )
        print(json.dumps({"ok": ok, "output": data}))
        return 0 if ok else 1
    finally:
        if order_file.exists():
            order_file.unlink()


if __name__ == "__main__":
    raise SystemExit(main())
