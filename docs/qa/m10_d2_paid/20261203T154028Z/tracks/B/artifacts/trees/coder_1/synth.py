#!/usr/bin/env python3
import sys
import json

if len(sys.argv) != 2:
    sys.exit(1)

try:
    with open(sys.argv[1], 'r', encoding='utf-8') as f:
        content = f.read()
        words = len(content.split())
        chars = len(content)
    print(json.dumps({"words": words, "chars": chars}))
    sys.exit(0)
except Exception:
    sys.exit(1)
