#!/usr/bin/env python3
import sys
import json

def main():
    if len(sys.argv) != 2:
        sys.exit(2)
    try:
        with open(sys.argv[1], 'r', encoding='utf-8') as f:
            data = f.read()
    except Exception:
        sys.exit(2)
    words = len(data.split())
    chars = len(data)
    print(json.dumps({"words": words, "chars": chars}), end="")

if __name__ == "__main__":
    main()
