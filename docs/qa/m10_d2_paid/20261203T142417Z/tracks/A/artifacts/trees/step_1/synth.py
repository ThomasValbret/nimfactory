#!/usr/bin/env python3
import sys

if __name__ == '__main__':
    with open(sys.argv[1], 'r') as file:
        text = file.read()
        words = len(text.split())
        chars = len(text)
        print(f'{{"words":{words},"chars":{chars}}}')
    sys.exit(0)