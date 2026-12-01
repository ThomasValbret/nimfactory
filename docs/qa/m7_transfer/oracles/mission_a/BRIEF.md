# Mission A — empty cwd (unknown)

Objective (given to builder only at launch):
Je veux un outil Python multi-fichiers `pair_diff` qui compare deux fichiers texte
passés en arguments et affiche sur UNE seule ligne trois entiers séparés par des
espaces : nombre de lignes du premier, nombre de lignes du second, nombre de
lignes communes exactes (égalité de contenu de ligne, ordre indifférent pour le
comptage d'intersection multiensemble minimal = lignes présentes dans les deux).
Exemple : left=`a\\nb\\nc\\nshared\\n` (4) right=`shared\\nx\\ny\\n` (3) → `4 3 1`.
Livrer aussi `tests/` et un `README.md`. Python 3 stdlib uniquement.
