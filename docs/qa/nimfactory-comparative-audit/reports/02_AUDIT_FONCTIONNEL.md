# 02 · Ce que l'opérateur peut faire aujourd'hui

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**OBSERVÉ** · Les deux programmes passent de texte à exécution sur ce serveur. Les parcours communs s'arrêtent à des frontières différentes. main renvoie un arbre candidat puis peut lancer une remise Git distincte. NF2 ferme la mission sur un paquet revérifié puis permet son extraction. Le statut de l'un ne garantit ni le critère de l'autre ni la satisfaction de la demande.

La [matrice fonctionnelle](../results/features.csv) rassemble le noyau, 58 capacités d'interface par branche et 40 besoins universels. Une ligne hors ligne peut être un essai du composant spécifié. Une ligne « conditions réelles » indique un fonctionnement vérifié sur au moins un cas, avec limites dans la référence jointe. « Défaillance » indique un contre-exemple et n'implique pas l'échec systématique. « Partiel » désigne une fraction du besoin décrite dans la colonne de portée. Les lignes issues du Studio et du catalogue d'écarts portent leur vocabulaire d'origine. Le chevauchement est volontaire, additionner les lignes serait trompeur.

## Construction et exploitation locale

| Linux amd64 | main | NF2 |
|---|---|---|
| Compilateur | Nim 2.4.2, pins vérifiés | même compilateur, modules standard et bibliothèques dynamiques |
| CLI release | 366,653 s, 15 238 736 octets | 9,117 s, 958 272 octets |
| Studio | 366,156 s, 15 072 592 octets | 3,180 s, 472 240 octets |
| Démarrage | CLI et Studio sans SDK, création de projet en racine réduite | GTK interactif, CLI hors arbre, extraction et exécution dans environnement filtré |
| Tests | Wave A, Wave B, profils, E2E, tests directs et hors CI détaillés en annexe | tests/test.sh, rc 0 en 24,366 s. Builder, registre et smoke GTK passés |
| Reproduction locale | Quatre artefacts identiques lors du second build | Deux binaires identiques au second build, respectivement 10,094 et 3,807 s |

Sur une autre copie, les [commandes Nimble NF2](../results/nimfactory2/nimble.json) ont aussi réussi hors ligne, build en 11,292 s et test en 29,932 s. Les tâches main ont partagé quatre cœurs. Les mesures ne sont pas un benchmark de compilation normalisé. Les deux contrôles de reproduction portent sur ce même serveur. [Rapport natif main](annexe_main.md), [second build](../results/main/native-rebuild.json), [builds NF2](../results/nimfactory2/native.json), [journal NF2](../evidence/builds/nf2-suite.txt), [versions de l'environnement](../results/environment.json).

**VÉRIFIÉ DANS LE CODE** · NF2 n'a pas de workflow GitHub Actions dans l'arbre figé. Son script reconstruit nf, exécute test_builder.py et test_store.nim puis ouvre le Studio avec Xvfb si xvfb-run et xauth existent. Le contrôle complémentaire de l'application graphique, les scripts de campagnes live et d'amendement payant ne sont pas appelés par test.sh. Les campagnes payantes préexistantes n'ont pas servi à cet audit. Les scénarios analogues ont été exécutés via le banc indépendant, avec un budget partagé. Sur main, 23 des 107 sources de tests repérées échappent au repérage direct des lanceurs. La liste et la méthode figurent dans [native-summary](../results/main/native-summary.json). Ce nombre ne dit pas combien échouent.

**OBSERVÉ** · L'absence de fichiers pkg-config gtk4 et gtksourceview-5 n'empêche pas la compilation de nfstudio. Les bibliothèques GTK 4.24.1, GtkSourceView 5.22, SQLite 3.54.1 et OpenSSL 3 de cette machine complètent les dépendances visibles dans ldd. Les masquer produit un diagnostic de chargement contenant le nom de la bibliothèque (GTK, GtkSourceView, SQLite). Une installation qui ne déploie que les binaires CLI ne fournit pas les compilateurs, l'affichage ni la chaîne de confinement. Les interpréteurs Python et Node sont requis hors de l'atelier pour les lanceurs correspondants.

**INFÉRÉ** · main a l'avantage d'un client navigateur et de contrats plus découplés pour une évolution serveur. Les scripts Bash et les chemins POSIX ne garantissent pas une distribution Windows. NF2 dépend du noyau Linux, de Bubblewrap, de renameat2, d'outils GNU, de noms de bibliothèques et de chemins de compilateurs spécifiques. Cf. nf2/runner.nim:44–60, nf2/buildtools.nim:7–37 et engine.nim:378–399. Un client natif macOS ou Windows pourrait déléguer à un worker Linux. Ce ne serait pas une preuve de compilation native sur ces hôtes. **NON TESTÉ** sur Windows et macOS.

## Fournisseurs

| Capacité | main | NF2 |
|---|---|---|
| OpenAI, gpt-5.4-mini-2026-03-17 | **OBSERVÉ** en standard et compact sur relais déclaré. Appels d'outils réels | **OBSERVÉ** en endpoint natif, modèle et URL fixes, sorties JSON Schema strictes, reasoning_effort low |
| Ollama local | **OBSERVÉ** qwen3:4b en GGUF local, requête expirée côté client après 120 s. Aptitude à finir **BLOQUÉE** dans cet essai | **ABSENT** |
| Ollama Cloud | **OBSERVÉ** mimo-v2.6-flash, 18 essais avec preset et relais natif /api/chat | **ABSENT** |
| Compatible OpenAI | **OBSERVÉ** URL locale paramétrable et transport chat. Compatibilité universelle **NON TESTÉE** | **ABSENT** du configurateur. Le changement de code de la variante n'est pas une option produit |
| Contrats et outils | **OBSERVÉ** JSON validé par le consommateur et outil workSearch, workCreate. Ne pas généraliser à une contrainte stricte fournisseur pour tous les presets | **OBSERVÉ** schéma strict pour plan, critique et fichiers. Pas de boucle ReAct générale |
| Choix économique par rôle, contexte long | **VÉRIFIÉ DANS LE CODE** choix de rôle. Les prix applicables sont gérés séparément du catalogue des noms | **ABSENT** pour la sélection. Plafond applicatif bien inférieur au contexte annoncé du modèle |

[Inventaire préalable](../results/providers.json) de 95 entrées OpenAI, 31 Cloud et 29 vues par le démon local. Certaines de ces dernières sont des relais Cloud. Le nom du démon ne suffit pas à établir la gratuité. Voir la [documentation Cloud](https://docs.ollama.com/cloud), les [tarifs](06_COUTS_ET_PERFORMANCES.md), main configuration/providers.nim:146–199 et NF2 contracts.nim:30–32, broker.nim:36–61. Le journal d'un fournisseur simulé ne qualifie aucun modèle commercial. Une grande fenêtre de contexte et les autres fournisseurs du catalogue demeurent **NON TESTÉS** en charge.

## Préparer, produire, reprendre

**OBSERVÉ** · La machine de NF2 fonctionne bien pour une petite application clairement formulée et demande une précision quand le choix des unités est explicitement suspendu. Elle refuse les cycles, références inconnues, doubles propriétaires, y compris ordonnés, et plans au-delà de dix tâches. Une liste d'obligations non vide peut néanmoins contenir une chaîne vide. La livraison n'impose pas la couverture de chaque fichier annoncé. Les exemples de l'option oracle entrent dans la planification. L'exécution du rejeu ignore la revue live et sérialise les travaux. [Annexe de versionnement](annexe_versions.md), [épreuves E et F](03_RESULTATS_E2E.md).

**OBSERVÉ** · main filtre les critères de présence isolés, admet un plan hiérarchique simulé et des questions facultatives. Des compétences requises peuvent bloquer effectivement un agent outillé. Le cas E_skill en json_patch se termine malgré le nom factice, sans démontrer que l'outil aurait été accordé. La voie recette, la voie commande et les vérifications héritées ne donnent pas les mêmes garanties. [Admission](01_ARCHITECTURES.md), [agents](04_AGENTS_ET_ORCHESTRATION.md), [interfaces](07_STUDIO_ET_WORKFLOWS.md).

**OBSERVÉ** · L'import NF2 accepte 96 petits fichiers dans la phase de capture puis arrive au courtier sans clé. 100, 1 000 et 10 000 sont rejetés trois fois chacun avant toute inférence. Les temps médians de refus sont 15,0, 16,4 et 8,9 ms, sans mesure de pertinence possible. La limite vaut 96 fichiers et 384 Kio, la construction du message jsonTail se limite normalement à 84 000 octets. [Relevé](../results/scale_nf2.json), nf2/runner.nim:62–76 et engine.nim:103–107. Le plafond de main est plus indirect. Le rappel des deux corps nécessaires tombe à zéro dès 1 000 fichiers sur le jeu principal. Le simple nom d'un dossier distracteur renverse la sélection. Aucun des deux parcours ne démontre la maîtrise des grands dépôts.

**PROPOSÉ** · Conserver le chemin court de NF2 derrière une autorité de preuve renforcée. Réutiliser les contrats d'agents, les chemins Git et le contrôle de workflow de main après contre-épreuves, selon les lots 12. Les langages qui nécessitent un runner de confiance ou un projet précompilé apparaissent séparément dans l'[annexe D2](annexe_langages.md).
