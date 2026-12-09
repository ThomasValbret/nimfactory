# M12-R2b2 — Entrées de test indépendantes, stdin et oracle hôte

Base main c3f3b504fdca48c92bddcfd95b9fc0406738b3ec, #75 fusionnée. CI #75 48357111329 : 12/12 verts ; job engine 148493267874 contient NF_R2B_COMPILED_CASES_OK et tous les témoins R2a. SDK/catalogue inchangés.

## Contrat et exécution

Extension additive de command_case /0.1. Les anciennes fixture_paths restent des références à des fichiers existants du candidat ; les nouvelles fixture_inputs sont des octets textuels fixés dans le contrat, pas des fichiers que le codeur doit produire.

~~~text
command_case:{"schema":"nimfactory.command-case/0.1","argv":["python3","app.py","@fixture:sample.csv"],"exit_code":0,"timeout_ms":5000,"fixture_inputs":{"sample.csv":"category,amount\nA,42\n"},"stdin_text":"extra\n","stdout_json":{"total":42}}
~~~

fixture_inputs : 1..8 noms simples ASCII (max 64 caractères), chaînes total <=8192 octets, chaque nom doit être référencé comme argument runtime @fixture:nom, ni chemin absolu ni traversal ni script/exécutable. stdin_text : chaîne 0..8192 octets (vide explicitement admis). Limite totale token 16384 inchangée. JSON strict et validation avant plan/amendement. Le moteur, et non le modèle de code, crée un répertoire temporaire privé hors arbre, matérialise fichiers en lecture seule POSIX, substitue uniquement les marqueurs admis dans argv du programme. Le compilateur reçoit uniquement sa commande hôte fixe et jamais les arguments runtime. stdin est transmis par redirection de fichier via wrapper POSIX fixe, arguments séparés, sans interpolation et sans écriture bloquante dans un pipe ; non-POSIX refuse cette route explicitement. Les cas sans stdin gardent leur fonctionnement. Le timeout couvre le programme. 

Le reçu brut garde cmd logique, execution_cmd physique, input_dir, inputs (nom, chemin, taille, SHA-256 ; stdin présent/vide distinct de l'absence), inputs_intact. Vérification avant et après exécution et après compilation avant runtime ; la comparaison de la preuve au contrat vérifie manifestes, argv et arbre. Une mutation détectée invalide le résultat ; les fichiers temporaires sont supprimés en fin d'appel (best effort). Aucun fichier de test ajouté à l'arbre. Les données figurant dans le contrat ne sont pas secrètes et peuvent être vues par le codeur ; elles sont indépendantes de ses écritures, pas une preuve anti-triche générale. Pas de nouvelle sandbox OS : même UID peut modifier temporairement/restaurer un fichier, imports/macro/code restent à confiner. Données synthétiques uniquement, pas de secrets dans les fixtures.

## Oracles

On réutilise ckOracle de la recette hôte et son contrôle existant hors arbre candidat. Pas de nouveau oracle_ref proposé par le LLM dans un token. Le ledger de clôture exige le véritable CheckResult ckOracle sur le même arbre pour les obligations d'oracle déclarées, conserve son observation brute, pas une preuve synthétique command. Les autres contrôles legacy gardent leur chemin historique. Cette tranche ne garantit pas l'immuabilité du fichier oracle entre runs ni sa qualité sémantique.

## Tests réels hors API

Banc test_objective_pipeline.nim (Wave B engine obligatoire) : fixture externe avec leurre candidat différent, stdin Unicode, 8192 octets, vide, programme ignorant stdin, altération fixture détectée, refus références inconnues/non-utilisées/traversal/type/taille, cas compilé Nim avec fixture et stdin, oracle hôte extérieur exécutant réellement app.py avec entrée 7 puis candidat incorrect, conservation exacte de la preuve. Les assertions antérieures restent. CI doit confirmer NF_R2B2_INDEPENDENT_INPUTS_OK, NF_R2B2_COMPILED_INPUTS_OK, NF_R2B2_HOST_ORACLE_OK. Aucun appel payant ni compilation locale.

## Suite

R3 admission exhaustive de critères, provenance et couverture des obligations, choix de cas discriminants et prévention des contrôles vacues. Il reste à qualifier la migration des anciennes recettes, la protection des oracles par empreinte/version, le contrôle d'effets OS et l'indépendance sémantique des tests. Pas de qualification live ni fusion.
