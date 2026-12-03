import sys
import json

if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(1)
    filename = sys.argv[1]
    try:
        with open(filename, 'r') as file:
            content = file.read()
            words = len(content.split())
            chars = len(content)
            output = json.dumps({'words': words, 'chars': chars})
            print(output)
            sys.exit(0) # Normal exit with output
    except Exception:
        sys.exit(1)