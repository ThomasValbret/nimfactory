import sys
from src.greet import greeting

def main():
    name = sys.argv[1] if len(sys.argv) > 1 else "world"
    print(greeting(name))

if __name__ == "__main__":
    main()
