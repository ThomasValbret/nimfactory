# M8 Lot F — Mission C (unknown multi-file, empty cwd)

Language: **JavaScript / Node.js** (stdlib only, no npm deps).  
Builder cwd starts **empty**. Oracles live **outside** the builder tree.

## Objective

Je veux un outil Node.js multi-fichiers `line_merge` (stdlib uniquement, aucune dépendance npm) qui compare deux fichiers texte passés en arguments et affiche sur UNE seule ligne trois entiers séparés par des espaces : nombre de lignes non vides du premier, nombre de lignes non vides du second, nombre de lignes non vides communes exactes (égalité après trim). Exemple left 3 non-vides / right 2 / 1 commune → `3 2 1`. Livrer aussi `test/` et `README.md`.

## Fixture (oracle)

left.txt:

```
alpha

beta
shared
```

right.txt:

```
shared
gamma
```

Expected stdout (exact, one line): `3 2 1`
