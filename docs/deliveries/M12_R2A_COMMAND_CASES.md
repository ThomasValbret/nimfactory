# M12-R2a — Contrôles de commande typés et preuve physique

Base 6a29b86536401777a13039d5c83a429e94a1e0f8 (#73), CI PR 48330554442 12/12 verte. Campagne experimental 0abc357 : L01 exécuté sans argument et mauvais code attendu ; L03 tests non exécutés (program_runs: commande), L17 faux done. R2a n'ajoute ni moteur d'exécution ni autorité de preuve.

## Format et utilisation

Le contrat existant ObjectiveContract /0.1 stocke encore des strings. Une chaîne command_case: suivie d'un objet JSON strict versionné est compilée en CheckSpec /0.2 (ckCommand, mandatory, cmd, Expectation, timeout). Le même token intégral est le check_id ; conserver sa représentation exacte entre étapes, plan, amendements et reçus. Une future migration canonique de l'identité des checks est distincte.

~~~text
command_case:{"schema":"nimfactory.command-case/0.1","argv":["python3","salute.py","Alice"],"exit_code":0,"timeout_ms":5000,"stdout_exact":"Bonjour, Alice!\n","stderr_exact":""}
command_case:{"schema":"nimfactory.command-case/0.1","argv":["python3","salute.py"],"exit_code":2,"timeout_ms":5000,"stdout_exact":""}
command_case:{"schema":"nimfactory.command-case/0.1","argv":["python3","-m","unittest","test_price.py"],"exit_code":0,"timeout_ms":5000,"stderr_contains":["Ran 3 tests","OK"]}
command_case:{"schema":"nimfactory.command-case/0.1","argv":["python3","-m","tally","sample.csv"],"exit_code":0,"timeout_ms":5000,"fixture_paths":["sample.csv"],"stdout_json":{"rows":1,"total":42}}
~~~

Obligatoires: schema/argv (2..32 chaînes)/exit_code entier 0..125/timeout_ms entier 1..60000. Optionnels: stdout_exact/stderr_exact (comparaison octets, même vide, pas de trim), stdout_json (un JSON strict en une ligne, LF/CRLF final facultatif, ordre des clés ignoré, doublons refusés), stdout_contains/stderr_contains (tableaux de sous-chaînes non vides, sensibles à la casse), fixture_paths (fichiers relatifs existants et présents littéralement dans argv). Sorties JSON et exact sont mutuellement exclusives sur stdout. Inconnus, doublons JSON et types non conformes refusés. Aucun fallback silencieux pour command_case malformé. Validation à ask/revise et validateObjectiveContract/amendement. Le planner et le reviser reçoivent le format ; aucune heuristique de run sans arguments ne s'ajoute à un command_case présent. Les tokens anciens explicites continuent d'exister (ne pas les mélanger avec les cases paramétrés sauf intention).

## Exécution et preuve

Les commandes admises sont python/python3 fichier.py, python/python3 -m module local, python/python3 -m unittest fichier(s).py ou discover -s dossier, node fichier.js/.mjs/.cjs, suivies des arguments littéraux. Ni shell arbitraire, ni python -c/node -e, ni module installé sans cible locale (exception stdlib unittest), ni path traversal/chemin absolu évident. Le runner vérifie les cibles/fixtures par realpath et existence avant spawn ; corps exact de cmd et exit attendu issus du token. Les variables sensibles connues et variables dangereuses de l'environnement sont filtrées selon les mécanismes existants ; politique réseau du runner inchangée. Le code candidat exécuté reste du code potentiellement non fiable : ce n'est pas une nouvelle sandbox OS ni une garantie de confinement général. Les effets sur l'arbre sont détectés avant/après et empêchent un pass (pas d'annulation atomique). Un échec de spawn/timeout ne peut pas passer même si exit attendu non nul. Les contrôles typed passent par CheckRunnerPort et son ArtifactStore ; raw observation conservée, stdout/stderr affichés séparément dans le reçu (aperçu borné 4096 octets, artefact complet), argv exact et exit observé. La clôture conserve le CheckResult réel (dont exit=2), ne synthétise pas une preuve à partir du contrôle projeté et ne réattribue pas un résultat à un autre arbre. Retention exige CheckResult exécuté/pass pour ces tokens. R1a reconnaît une assertion comportementale concrète, pas exit=0 seul.

## Tests et périmètre

Banc existant test_objective_pipeline.nim : L01 trois cas, Unicode et argument à espaces, no-arg exit 2 stdout vide, stub/wrong LF bloqués, ledger conserve véritable observation ; L03 unittest positif (3 tests) puis régression ; module JSON avec fixture existante, recette et route générique, doublon JSON/ligne supplémentaire/missing fixture ; refus shell, inline code, traversal, champ inconnu, duplicate key, symlink hors arbre, mutation et timeout ; ask malformé sans publication puis plan correct et run local avec mock. Aucun appel LLM payant. Assertions précédentes conservées ; compilation et CI à obtenir.

R2a volontairement borné à Python/Node et aux fixtures existantes. Compilation Nim/Go, création de fixtures contrôlées hors arbre candidat, entrée stdin, oracles externes indépendants et refus exhaustif des vieux checks inconnus relèvent de R2b/R3. Pas de preuve de couverture sémantique universelle, ni de qualification live. Le projet peut encore être bloqué si une vieille obligation incorrecte est retenue (utiliser amendement explicite R1b). Le résultat attendu ne doit jamais être inventé à partir du candidat. Pas de changement SDK, catalogue, dépendance ou fusion.

Revue après publication : le préfixe command_case: est réservé aux critères inline ; une recette qui l'emploie comme check_id est refusée explicitement, jamais filtrée silencieusement. Les autres checks obligatoires de recette restent exécutés, même avec une case inline. Le fallback générique d'une recette exclut les cases inline (pas de double exécution). Contre-épreuves ajoutées au banc.

Revue CI : test_objective_pipeline.nim ne figurait pas dans la partition Wave B actuelle ; les précédents runs verts ne prouvaient donc pas l'exécution de ce banc. Ajout explicite dans le shard engine (13 au lieu de 12, 29 total), sans modifier les index existants. Cela rend également obligatoires les contre-épreuves R1b antérieures. Le banc n'est validé qu'après CI effective.
