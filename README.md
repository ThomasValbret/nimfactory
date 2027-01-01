# NimFactory 2

Builder logiciel en Nim et Studio natif pour Linux x86-64. Une mission reçoit une demande, construit un plan et un candidat, exécute les contrôles, puis vérifie le paquet dans un répertoire extrait avant de déclarer la livraison. Le registre conserve les étapes, les appels, les réservations et les reçus de chaque projet.

- [Dossier d’architecture](docs/architecture/README.md)
- [Choix du pilote](docs/WORKING_DOCUMENT.md)
- [Qualification et limites](docs/deliveries/NIMFACTORY2.md)

## Construire

Nim 2.4+, un compilateur C, libsqlite3, libcrypto, les certificats TLS système, Bubblewrap, GNU coreutils, prlimit et GNU tar. Studio utilise les bibliothèques d'exécution GTK4, GtkSourceView 5 et Cairo. Les contrôles d’applications natives utilisent Xvfb, xauth et xwininfo. Chaque profil déclare son interpréteur ou compilateur.

```bash
mkdir -p build
nim c -d:release -d:ssl --hints:off -o:build/nf src/nf.nim
nim c -d:release --hints:off -o:build/nfstudio src/nfstudio.nim
bash tests/test.sh
```

`nimble build` et `nimble test` fournissent les mêmes points d'entrée.

## Construire un projet avec OpenAI

Transmettre `OPENAI_API_KEY` dans l'environnement du processus de confiance. Fixer un répertoire de travail privé et un plafond en micro-USD avant une génération payante. Le prix de la configuration courante est indiqué dans le reçu.

```bash
build/nf init --root:"$PWD/.nf2" --limit:1500000
build/nf build --root:"$PWD/.nf2" --project:inventaire --command:creation-1 \
  --profile:nim --budget:1500000 \
  --prompt:"Crée une CLI qui totalise des montants entiers lus depuis stdin et imprime le résultat suivi de LF. Refuse les entrées invalides avec le code 2."
build/nf list --root:"$PWD/.nf2"
build/nf budget --root:"$PWD/.nf2"
```

Lire le champ `run` du reçu. Pour exporter, inspecter et reprendre une mission, utiliser cet identifiant.

```bash
build/nf inspect --root:"$PWD/.nf2" --run:IDENTIFIANT
build/nf export --root:"$PWD/.nf2" --run:IDENTIFIANT --dest:"$PWD/inventaire"
./inventaire/bin/app
```

L'export contient les sources, les ressources, `bin/app`, `contents.json` et un guide de lancement. Un paquet Nim ou Go contient l'exécutable. Un paquet Python ou Node contient un lanceur qui utilise l'interpréteur installé sur le poste. Une application native produite nécessite GTK4 si elle l’utilise.

## Travailler sur un projet

- `--import:DIR` prend un instantané des sources. Le dépôt d'origine reste en lecture seule. Exclure les fichiers privés du dossier soumis au modèle et fournir une racine de projet à la taille compatible avec le profil.
- `amend --run:ID --prompt:...` permet de répondre à une clarification ou d’évoluer depuis une livraison existante. Fournir `--oracle:FILE` si l'amendement change le comportement que l’oracle précédent impose.
- `--oracle:FILE` ajoute des cas indépendants. Chaque cas est une série d'invocations partageant un espace de données temporaire. Voir [le format](tests/fixtures/example-oracle.json).
- `--workflow:FILE` valide un plan saisi par l’utilisateur avec le même compilateur. Les travaux prêts et indépendants peuvent être traités par deux agents. L'intégration et les contrôles finaux sont ordonnés.
- `pause` et `cancel` demandent un arrêt à la prochaine frontière d’exécution. `resume` réutilise les réponses déjà comptabilisées. Une tentative de coût inconnu conserve sa réservation et demande un rapprochement.
- Le constructeur scelle les contrôles proposés dans le plan avant le codage. Les reçus distinguent ces contrôles des oracles indépendants ajoutés à la mission. Les contrôles de lancement GTK utilisent un affichage jetable.

## Studio

```bash
NF2_ROOT="$PWD/.nf2" build/nfstudio
```

Depuis la session graphique Linux qui a accès au répertoire serveur, ouvrir le projet, saisir la demande et lancer une construction. Les onglets affichent le code, le graphe avec ajout et retrait de liens, un plan éditable et les reçus. Ouvrir un fichier livré crée un brouillon. Une nouvelle construction peut reprendre ce brouillon. La commande d’export vérifie l'archive et crée un nouveau dossier.

Le Studio pilote le même moteur que la CLI. Les opérations payantes utilisent l’enveloppe initialisée et le budget de la demande. Pour un essai du client graphique sur une machine sans affichage actif, lancer `xvfb-run -a build/nfstudio --smoke`.

## Essai gratuit reproductible

```bash
build/nf build --root:"$PWD/.nf2" --project:demo --command:demo-1 \
  --prompt:"Convertis stdin en hexadécimal sans LF" \
  --replay:tests/fixtures/example-replay.json --oracle:tests/fixtures/example-oracle.json
```

Ce rejeu reproduit un premier candidat qui ajoute un LF, son rejet, puis une correction qualifiée. Le même identifiant de commande redonne la mission existante.
