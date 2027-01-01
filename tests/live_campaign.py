"""Campagne avec contrôles indépendants. OPENAI_API_KEY provient de l'environnement."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument("--binary", required=True, type=Path)
parser.add_argument("--root", required=True, type=Path)
parser.add_argument("--limit", required=True, type=int, help="Enveloppe cumulative en micro-USD")
parser.add_argument("--cases", nargs="+", required=True)
args = parser.parse_args()
args.root.mkdir(mode=0o700,parents=True,exist_ok=True)

def step(argv=(), stdin=b"", stdout=b"", code=0):
    return {"args":list(argv),"stdinHex":stdin.hex(),"stdoutHex":stdout.hex(),"stderrHex":"","exit":code}

def check(name, *steps):
    return {"name": name, "steps":list(steps)}

cases = {
    "nim-bytes": ("nim","""Crée une commande Nim sans dépendance. Lis les octets de stdin et écris
leur hexadécimal ASCII minuscule sans séparateur ni saut de ligne. Flux vide accepté, stderr vide, code 0.""",
        [check("exact",step(stdin=b"\x00\xff\nB",stdout=b"00ff0a42")),check("empty",step())]),
    "nim-intervals": ("nim","""Écris une CLI Nim. Lis sur stdin un JSON de paires d'entiers [début,fin],
bornes inclusives. Trie par début puis fusionne seulement les intervalles qui se chevauchent ou partagent
une borne. Les intervalles contigus [1,2] et [3,4] restent distincts. Succès code 0, JSON compact suivi de LF.
Si le JSON n'est pas une liste de paires d'entiers bien ordonnées, code 2 et stdout/stderr vides.
Exemples [[3,4],[1,2]] donne [[1,2],[3,4]]. [[2,5],[1,2],[5,7]] donne [[1,7]].""",
        [check("ordered",step(stdin=b"[[3,4],[1,2]]",stdout=b"[[1,2],[3,4]]\n")),
         check("negative",step(stdin=b"[[-9,-5],[-5,1],[9,9]]",stdout=b"[[-9,1],[9,9]]\n")),
         check("invalid",step(stdin=b"{}",code=2),step(stdin=b"[[3,2]]",code=2))]),
    "stock-python": ("python","""Crée un outil de stock Python avec sqlite3 intégré. Les arguments exacts sont get ARTICLE ou add ARTICLE ENTIER. Exemple get A dans une base neuve doit retourner 0 suivi de LF. L'article est obligatoire pour get et add. La base est stock.db dans NF_DATA_DIR ou le dossier courant. get renvoie le solde
(0 si absent), add applique un entier signé et affiche le nouveau solde. Une sortie réussie contient l'entier
suivi de LF. Refuser tout solde négatif, entier invalide ou mauvaise commande avec code 2, aucune sortie et aucun changement.""",
        [check("durable",step(["get","A"],stdout=b"0\n"),step(["add","A","9"],stdout=b"9\n"),
                step(["add","A","-10"],code=2),step(["get","A"],stdout=b"9\n"),step(["get","B"],stdout=b"0\n"),
                step(["add","B","3"],stdout=b"3\n"),step(["get","B"],stdout=b"3\n"))]),
    "go-select": ("go","""Écris une commande Go sans dépendance. Arguments K N N ... . Affiche le K-ième
plus petit entier signé distinct, en partant de 1. Les entiers N sont des décimaux signés sur 32 bits.
Succès code 0, entier et LF. En cas d'argument invalide, de K hors plage ou de données insuffisantes,
code 2, stdout et stderr vides. Exemple 2 4 -1 4 0 donne 0.""",
        [check("rank",step(["2","4","-1","4","0"],stdout=b"0\n"),
                step(["1","2147483647","-2147483648"],stdout=b"-2147483648\n")),
         check("reject",step(["2","1","1"],code=2),step(["1","2147483648"],code=2))]),
    "node-tri": ("node","""Crée une CLI Node.js sans dépendances. L'entrée standard contient
une liste JSON d'entiers signés de 32 bits. Écris les entiers distincts en ordre décroissant sous
forme de JSON compact avec LF. Refuse avec code 2 et sans sortie les objets, flottants, nombres
hors bornes et JSON invalide.""",
        [check("normal",step(stdin=b"[4,2,4,0,-9]",stdout=b"[4,2,0,-9]\n")),
         check("refus",step(stdin=b"{}",code=2),step(stdin=b"[1.5]",code=2),step(stdin=b"[2147483648]",code=2))]),
    "parallel-report": ("nim","""Construis une CLI Nim en trois fichiers. src/reader.nim exporte
proc parseValues*(input: string): seq[int] qui lit des entiers séparés par des espaces.
src/summary.nim exporte proc summarize*(values: seq[int]): string qui donne
le total et le nombre sous la forme total:nombre. src/main.nim lit stdin et compose les deux.
Les deux modules doivent pouvoir être construits indépendamment, sans imports entre eux. La sortie se termine par LF.
Entrée non entière ou vide: code 2 et aucune sortie. Aucune dépendance externe.""",
        [check("negative",step(stdin=b"7 -1 0",stdout=b"6:3\n")),check("invalid",step(stdin=b"2 X",code=2))]),
    "bureau-taches": ("desktop","""Fais-moi une petite application native de bureau Linux en Nim pour noter les tâches
de mon atelier, les cocher et les retrouver demain. Fenêtre GTK4 en français, avec saisie, ajout, liste et état terminé.
Conserve les tâches sur disque et réutilise la même logique pour le terminal. Interface CLI pour les contrôles :
add TEXTE crée une tâche, id entier croissant dès 1, et affiche l'identifiant suivi de LF.
done ID coche la tâche et affiche l'identifiant suivi de LF. list affiche chaque tâche dans l'ordre avec trois
champs séparés par des tabulations (identifiant, open ou done, texte), LF après chaque ligne.
add vide et done inconnu renvoient 2 sans sortie et sans changement. Utilise NF_DATA_DIR pour les tests,
et un répertoire utilisateur par défaut. Aucune dépendance autre que GTK4 et bibliothèque standard Nim.
L'option --nf-smoke ouvre la vraie fenêtre, écrit NF_UI_READY suivi de LF, puis ferme automatiquement.""",
        [check("restart",step(["list"]),step(["add","Inventaire"],stdout=b"1\n"),
                step(["add","Etiquettes"],stdout=b"2\n"),step(["done","1"],stdout=b"1\n"),
                step(["list"],stdout=b"1\tdone\tInventaire\n2\topen\tEtiquettes\n")),
         check("invalid",step(["done","999"],code=2),step(["add",""],code=2),step(["list"]))]),
}

def command(*words):
    proc = subprocess.run([str(args.binary.resolve()), *words, f"--root:{args.root.resolve()}"],
                          capture_output=True,text=True,timeout=1700)
    return proc.returncode, json.loads(proc.stdout) if proc.stdout else {"error":proc.stderr[:500]}

def run(name):
    profile, prompt, tests = cases[name]
    oracle = args.root / (name + "-oracle.json")
    oracle.write_text(json.dumps(tests))
    clock = time.monotonic()
    workflow_flags = []
    if name == "parallel-report":
        workflow = args.root / "parallel-workflow.json"
        workflow.write_text(json.dumps({
            "title":"Rapport", "intent":prompt, "entry":"src/main.nim","profile":"nim","question":"",
            "obligations":["Relier deux modules indépendants et refuser les entrées invalides"],
            "work":[
                {"name":"reader","paths":["src/reader.nim"],"dependencies":[],"objective":"Exporter parseValues(input: string): seq[int]"},
                {"name":"summary","paths":["src/summary.nim"],"dependencies":[],"objective":"Exporter summarize(values: seq[int]): string, sans LF"},
                {"name":"main","paths":["src/main.nim"],"dependencies":["reader","summary"],"objective":"Lire stdin, intégrer les deux modules"},
            ],"probes":[check("direct",step(stdin=b"1 2 3",stdout=b"6:3\n"))]
        }))
        workflow_flags.append(f"--workflow:{workflow}")
    rc, result = command("build",*workflow_flags,f"--project:{name}",f"--command:campaign-{name}",f"--profile:{profile}",
                         f"--prompt:{prompt}",f"--oracle:{oracle}",f"--budget:{min(3000000,args.limit)}")
    if result.get("status") == "done":
        dest = args.root / ("export-"+name)
        export_rc, export = command("export",f"--run:{result['run']}",f"--dest:{dest}")
        assert export_rc == 0, export
    result["qualification"]={"seconds":round(time.monotonic()-clock,3),"rc":rc}
    (args.root/(name+"-result.json")).write_text(json.dumps(result,ensure_ascii=False,indent=2))
    print(name,result.get("status"),result["qualification"]["seconds"],flush=True)

rc,data=command("init",f"--limit:{args.limit}")
assert rc==0,data
with ThreadPoolExecutor(max_workers=2) as pool:
    list(pool.map(run,args.cases))
_,totals=command("budget")
print(json.dumps(totals))
