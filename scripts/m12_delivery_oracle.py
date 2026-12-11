#!/usr/bin/env python3
"""Host-owned delivery oracle for the T05 seeded Git project."""
import sys
from m12_campaign_oracles import oracle

if __name__=="__main__":
    try:
        ok=len(sys.argv)==2 and oracle("modify",sys.argv[1])["ok"]
    except Exception:
        ok=False
    print("PASS" if ok else "FAIL")
    raise SystemExit(0 if ok else 1)
