## Témoin de test N01 uniquement. Ne pas l'utiliser comme recette de production.
import std/strutils

while not stdin.endOfFile:
  let b = stdin.readChar()
  stdout.write(toHex(ord(b), 2).toLowerAscii())
when defined(mutationLf):
  stdout.write("\n")
