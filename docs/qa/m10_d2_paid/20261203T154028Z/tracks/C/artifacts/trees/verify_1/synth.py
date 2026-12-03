#!/usr/bin/env python3
import sys
import json

if len(sys.argv) != 2:
    sys.exit(1)

filename = sys.argv[1]
try:
    with open(filename, 'r', encoding='utf-8') as f:
        content = f.read()
except Exception:
    sys.exit(1)

words = len(content.split())
chars = len(content)

print(json.dumps({"words": words, "chars": chars}))
