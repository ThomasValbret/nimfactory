# NimFactory 2

Builder logiciel en Nim et Studio natif pour Linux x86-64. Une mission reçoit une demande, construit un plan et un candidat, exécute les contrôles, puis vérifie le paquet dans un répertoire extrait avant de déclarer la livraison. Le registre conserve les étapes, les appels, les réservations et les reçus de chaque projet.

- [Dossier d’architecture](docs/architecture/README.md)
- [Choix du pilote](docs/WORKING_DOCUMENT.md)
- [Qualification et limites](docs/deliveries/NIMFACTORY2.md)

## Construire

Nim 2.4+, un compilateur C, libsqlite3, libcrypto, les certificats TLS système, Bubblewrap avec `--json-status-fd`, GNU coreutils et GNU tar. Le superviseur Linux requiert `close_range` avec `CLOSE_RANGE_CLOEXEC`, `prctl` et procfs. Studio utilise les bibliothèques d'exécution GTK4, GtkSourceView 5 et Cairo. Les contrôles d’applications natives utilisent Xvfb, xauth et xwininfo. Chaque profil déclare son interpréteur ou compilateur.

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

Choisir une mission dans la liste. Pour créer un projet, saisir son identifiant et cliquer sur **Nouveau** avant de saisir la demande. Modifier le seul identifiant ne change pas la sélection. Les onglets affichent le code, le graphe avec ajout et retrait de liens, le plan éditable et les reçus.

- **Ouvrir** lit la version choisie. **Enregistrer le brouillon** prépare le fichier pour la prochaine construction. Le champ d'import montre alors une référence `draft:…`. **Construire** reprend les fichiers enregistrés. **Exécuter le plan** utilise aussi le plan édité. **Amender la mission** part de la mission indiquée et de sa base publiée.
- Le changement de mission et la fermeture normale conservent le texte en cours, y compris les onglets masqués. Revenir à la mission pour le retrouver. Enregistrer explicitement le code avant de l'inclure dans une construction. Si la pointe du projet change, conserver le brouillon et sélectionner la version courante pour construire.
- Pour importer un dossier externe, saisir son chemin dans le contexte destinataire. Vider le champ pour reprendre la base du projet. Les anciens dossiers internes `drafts/` et `workflows/` restent intacts. Pour récupérer un ancien travail, inspecter ses fichiers hors de Studio, copier uniquement les sources choisies dans un dossier externe et l'importer explicitement. Pour un ancien plan, relire le JSON avant de le saisir dans le bon onglet.
- **Exporter** vérifie l'archive de la mission choisie et crée un nouveau dossier. Un brouillon en cours ne modifie aucune livraison.

Le Studio pilote le même moteur que la CLI. Les opérations payantes utilisent l’enveloppe initialisée et le budget de la demande. Pour un essai du client graphique sur une machine sans affichage actif, lancer `xvfb-run -a build/nfstudio --smoke`.

## Essai gratuit reproductible

```bash
build/nf build --root:"$PWD/.nf2" --project:demo --command:demo-1 \
  --prompt:"Convertis stdin en hexadécimal sans LF" \
  --replay:tests/fixtures/example-replay.json --oracle:tests/fixtures/example-oracle.json
```

Ce rejeu reproduit un premier candidat qui ajoute un LF, son rejet, puis une correction qualifiée. Le même identifiant de commande redonne la mission existante.


## Qualification hors ligne C01

Sous Linux, ajouter aux prérequis de construction Xvfb, xauth, D-Bus, AT-SPI, GI pour Python 3 avec les types Atspi 2.0 et python-xlib. `bash tests/test.sh` ou `nimble test` exécute la suite native et les contrôles C01, C01-Q et C02, y compris le bureau virtuel obligatoire. Pour le seul parcours GTK après compilation, lancer `bash tests/c01_gtk.sh`. Le pilote utilise le rejeu de la CLI à budget nul.

[Reproduction avant et après correction](docs/deliveries/CONVERGENCE_C01_PROJECT_ISOLATION.md) · [Résultats structurés](docs/deliveries/c01/results.json)

Pour le seul parcours de terminaison des processus, compiler `build/nf` puis lancer `bash tests/c02.sh`. Le banc exige aussi Python 3, GTK4, Xvfb et le confinement réel. Voir le [contrat des observations, les prérequis et la contre-épreuve V21](docs/deliveries/CONVERGENCE_C02_PROCESS_OUTCOMES.md).
