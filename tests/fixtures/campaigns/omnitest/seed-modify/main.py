import sys
from stats import total

if __name__ == "__main__":
    if len(sys.argv)<2:
        sys.exit(2)
    try:
        print(total([int(x) for x in sys.argv[1:]]))
    except ValueError:
        sys.exit(2)
