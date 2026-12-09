# M12-R2b1 — Cas compilés Nim/Go

Base main fc4b47b0f44ffed6595186c881298e1aa89ad6ab, merge #74. CI #74 48337352203 : 12/12 verts ; job engine 148422253173 contient NF_OBJECTIVE_AMENDMENT_OK, NF_R2_L01_L03_CASES_OK, NF_R2_JSON_FIXTURE_OK, NF_R2_CASE_BOUNDARIES_OK, NF_R2_PLAN_TO_DONE_OK. R2b1 vise L05.

## Contrat et exécution

Le format command_case:JSON /0.1 est étendu, sans modifier les tokens historiques : argv ["nim","stats.nim","-4","10","0"] ou ["go","main.go","Alice"]. Le premier argument désigne la toolchain et le deuxième le source relatif ; le reste est uniquement argv du programme. Exemple :

~~~text
command_case:{"schema":"nimfactory.command-case/0.1","argv":["nim","stats.nim","-4","10","0"],"compile_timeout_ms":60000,"timeout_ms":5000,"exit_code":0,"stdout_exact":"-4 10 6\n"}
~~~

compile_timeout_ms 1..60000 (défaut 60000), uniquement Nim/Go. Les flags compilateur sont hôte-owned : Nim c avec skipUserCfg/skipParentCfg/skipProjCfg, nimcache et out dans dossier temporaire ; Go build -trimpath, fichier local unique, modules et téléchargements Go désactivés, CGO désactivé, cache privé. Refus des flags et paths non admis au parseur. Vérifie source et fixtures existants par la voie R2a. Exécutable compilateur résolu par PATH hôte, refus s'il pointe dans le candidat. Répertoire temporaire privé hors arbre, supprimé en fin d'appel (best effort). Compiler et programme ont leurs plafonds distincts. Aucune exécution si compilation échoue, même si code de sortie attendu correspond par hasard au code compilateur.

Le CheckResult final utilise exit réel du programme, pas celui du compilateur. L'observation brute contient cmd logique, compile (cmd, spawn_ok, timed_out, exit_code, stdout/stderr, arbre après), execution_cmd physique, binary_sha256, stdout/stderr du programme, tree_id_after. Le vérificateur exige un reçu compile cohérent avec la commande fixe et les arguments exécutés. Empreinte du binaire avant/après, arbre inchangé avant/après chaque phase. Les logs de compilation sont projetés avec aperçu borné, artefact complet conservé. R2a garde son identité de check et son ledger.

## Tests réels hors API

Banc test_objective_pipeline.nim déjà inclus dans Wave B engine : Nim avec module local et argv signé, no-arg exit 2, aucune sortie de compilation dans stdout, pas de binaire/cache dans candidat, reçus compilateur et binaire, compilation incorrecte ne peut pas satisfaire exit 1 attendu, Go source autonome et argument Unicode, refus flag/chemin/timeout invalides. CI nécessaire pour confirmer le témoin NF_R2B_COMPILED_CASES_OK ; aucun appel payant, pas de fusion.

## Limites / suite

Go mono-source avec stdlib, pas build multi-package ni dépendances distantes. Nim modules locaux admis via imports ; aucun support garanti des projets nimble ou configurations projet. Les flags compiler fixes ne confinent pas les macros Nim/compile-time, imports ou effets arbitraires du code candidat : le runner existant filtre env et tente fermeture réseau, sans garantie sandbox OS. Détection de modification finale, pas prévention ni rollback. Compilation par scénario (coût/temps non mutualisés), pas de préemption garantie de descendants ni cache partagé. R2b2 : fixtures indépendantes du candidat et stdin borné, qualification des oracles externes ; R3 admission/couverture. Aucun changement de SDK ni recette historique.
