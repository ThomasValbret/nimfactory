import sys
import json

# Vérifie si un fichier a été fourni en argument
if len(sys.argv) != 2:
    sys.exit(1)

# Ouvre le fichier donné en argument
file_path = sys.argv[1]
try:
    with open(file_path, 'r', encoding='utf-8') as f:
        content = f.read()
except FileNotFoundError:
    sys.exit(1)

# Calcule le nombre de mots et de caractères
words_count = len(content.split())
chars_count = len(content)

# Crée le dictionnaire pour le format JSON
result = {'words': words_count, 'chars': chars_count}

# Affiche le résultat au format JSON
print(json.dumps(result))

sys.exit(0)