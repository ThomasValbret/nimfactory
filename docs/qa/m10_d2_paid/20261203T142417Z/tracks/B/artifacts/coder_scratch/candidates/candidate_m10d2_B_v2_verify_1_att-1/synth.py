import sys
import json

# Ensure a file path is provided
if len(sys.argv) != 2:
    sys.exit(1)

file_path = sys.argv[1]

try:
    with open(file_path, 'r') as f:
        content = f.read()
except FileNotFoundError:
    sys.exit(1)

words = len(content.split())
chars = len(content)

# Print JSON output only if valid
print(json.dumps({"words": words, "chars": chars}))

# Exit with a status of 0
sys.exit(0)