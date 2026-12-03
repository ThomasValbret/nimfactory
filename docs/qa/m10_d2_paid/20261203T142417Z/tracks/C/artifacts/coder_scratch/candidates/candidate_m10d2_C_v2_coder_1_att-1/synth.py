import json
import sys

if __name__ == "__main__":
    # Check if a file argument is provided
    if len(sys.argv) != 2:
        sys.exit(1)

    filename = sys.argv[1]
    try:
        with open(filename, 'r', encoding='utf-8') as file:
            content = file.read()
            words = len(content.split())
            chars = len(content)
            output = json.dumps({"words": words, "chars": chars})
            print(output)
            sys.exit(0)
    except Exception as e:
        sys.exit(1)