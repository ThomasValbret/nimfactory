#!/usr/bin/env python3
import sys
import json

if len(sys.argv) != 2:
    sys.exit(1)

file_path = sys.argv[1]
try:
    with open(file_path, 'r', encoding='utf-8') as f:
        content = f.read()
except Exception:
    sys.exit(1)

words = len(content.split())
chars = len(content)

result = {"words": words, "chars": chars}
print(json.dumps(result))