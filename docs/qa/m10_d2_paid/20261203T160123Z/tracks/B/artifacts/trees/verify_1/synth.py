import sys
import json

if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(1)
    path = sys.argv[1]
    try:
        with open(path, 'r', encoding='utf-8') as f:
            content = f.read()
        words = len(content.split())
        chars = len(content)
        print(json.dumps({"words": words, "chars": chars}))
    except Exception:
        sys.exit(1)
