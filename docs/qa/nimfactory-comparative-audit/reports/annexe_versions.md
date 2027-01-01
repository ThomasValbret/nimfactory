# Vérifier ce qui arrive à destination

**main** `10a1b48c9404950ad531e198e226d9785a709b24` · **nimfactory2** `c61d726e381c71d4dfe236f7a147155abde94ab5`.

**OBSERVÉ** · Les deux voies savent protéger une version antérieure dans plusieurs cas précis. Leurs unités de livraison sont différentes. L'API de main intervient sur l'arbre Git de destination. La CLI de NimFactory 2 (NF2) garde un répertoire publié par mission et extrait sur demande un paquet dans un répertoire neuf. Aucun de ces essais ne mesure la qualité de programmation d'un modèle.

## Conditions et reproduction

Depuis la racine d'audit, sur Linux avec Git, Nim 2.4, Python 3, util-linux et Bubblewrap disponibles et les exports décrits dans REPRODUCTION.md, lancer les commandes suivantes.

```bash
python3 campaign/versions_main.py --repo /tmp/nfc27/main
python3 campaign/versions_git.py --repo /tmp/nfc27/main
python3 campaign/versions.py --binary /tmp/nfc27/nimfactory2/build/nf
python3 campaign/versions_boundaries.py --binary /tmp/nfc27/nimfactory2/build/nf
```

Utiliser `--out` pour écrire un nouveau JSON sans remplacer la mesure conservée. Budget nul, environnement explicite et aucun secret. Les témoins sont créés à neuf dans un répertoire temporaire, hors des candidats. L'interpréteur qui exécute les programmes de l'oracle additionnel NF2 n'a accès ni au contrôleur ni à ses attentes. Le témoin de main ne contient que des fichiers texte. Les refus applicatifs capturés par la sonde Nim se lisent dans `observation.refused`, le code de processus de la sonde signale seulement une panne de celle-ci. Les coûts sont nuls pour ces seuls scénarios.

**BLOQUÉ, puis repris** · Le confinement externe initial de la CLI NF2 a empêché le confinement natif de monter procfs, puis d'établir la correspondance des UID avec /proc en lecture seule. Les journaux sont conservés dans [versions_nested_blocked.json](../results/versions_nested_blocked.json) et [versions_nested_uid_blocked.json](../results/versions_nested_uid_blocked.json). La campagne finale utilise `unshare --net` autour de cette CLI de confiance, les espaces jetables, les fixtures locales inoffensives et toutes les protections natives. Le premier essai bloqué a entraîné un appel simulé de réparation du code après une erreur de montage. L'erreur de rejeu manquant masque alors le premier diagnostic dans le statut final. Voir NF2 `src/nf2/engine.nim:283–296`.

## main · 14 essais du module local_delivery

**OBSERVÉ** · La sonde [versions_main.nim](../campaign/versions_main.nim) est compilée en dehors du dépôt et appelle le code original, sans changement de sources. L'identité de son binaire est différente de la CLI et figure dans [versions_main.json](../results/versions_main.json). Ce parcours ne fournit ni journal de projet ni contrat de mission complet à `deliverLocalTree`. Il passe par la preuve d'aperçu. Vérifications par un programme Python extérieur au candidat puis par lecture des fichiers, du statut et de l'historique Git. L'oracle compare le contenu de trois fichiers. Il accepte le témoin correct, rejette l'arbre initial et rejette un contenu de remplacement erroné.

| Cas dans tests | Observation | Limite ou interprétation |
|---|---|---|
| regular | Inspection, aperçu, acceptation, création de la branche audit-delivery et commit. user.txt demeure non suivi et intact. | Le contrôle final cible la destination dont l'empreinte diffère effectivement de celle du candidat. |
| nogit | Initialisation Git et livraison locale réussies. | Création d'un dépôt à prendre en compte dans le consentement à la livraison. |
| linked | Livraison dans un worktree préparé par le banc, origine à la valeur 0. | Création du worktree par le moteur non démontrée. |
| rollback | Deuxième commit compensatoire. shift.txt revient à 0, new.txt disparaît, index propre. | Les deux commits et la base restent accessibles. |
| owner, head | Retour refusé après édition du chemin géré ou avancement de HEAD. | Le contenu privé à 40 ou le commit ultérieur sont conservés. |
| stale, collision | Refus après modification du candidat entre aperçu et acceptation, ou du fichier cible avant application. | Dans ce dernier cas la destination garde la valeur 22. |
| dirty, index | Capture automatique refusée en présence d'un fichier non suivi. Remise manuelle refusée lorsque l'index contient un ajout. | L'ajout reste indexé. La capture automatique est plus restrictive que l'inspection manuelle. |
| denied | Oracle volontairement négatif uniquement en destination. Remise refusée, fichiers et historique rétablis. | La branche active reste audit-delivery. La compensation couvre le delta de fichiers et laisse un effet Git visible. |
| oracle, mutant | Changement de l'oracle entre aperçu et remise refusé. Mutation à 3 rejetée dès l'aperçu. | Un contrôle correct de contenu ne valide pas toutes les métadonnées. |
| mode | Le bit exécutable propriétaire a été ajouté après l'aperçu. Empreinte avant et après identique, livraison acceptée, destination exécutable. | La preuve d'identité du contenu ignore cette modification. Ce témoin ne mesure pas un changement de code ni une exécution malveillante. |

**VÉRIFIÉ DANS LE CODE** · Dans `src/nimfactory/project/local_delivery.nim`, la capture exige la propreté Git (242–264). L'aperçu compare contenu et oracle (356–419). La sélection de branche (466–477) précède le contrôle de destination et l'application du delta (810–952). La compensation de fichiers vit dans `applyDelta` (612–750). Le retour (1105–1153) vérifie HEAD, branche et préimages avant d'inverser le delta. L'identité de `tree_id.nim:28–41` n'intègre que chemin, taille et empreinte de contenu. **PROPOSÉ** · Versionner un manifeste qui lie type, contenu et mode pertinent, l'utiliser de l'aperçu à la remise. Inverser le témoin par retrait du bit d'un exécutable avant acceptation. Journaliser et réconcilier aussi le changement de branche.

### K supplémentaire · conflit réel dans l'index

**OBSERVÉ · témoin Git externe** · [Le journal Git](../results/versions_git.json) sépare `git_witness`, exécuté par le banc, de `stages`, qui inclut les appels au module. Le banc crée un dépôt jetable, un second worktree et un dépôt bare local accessible seulement par protocole fichier. Après publication de la base, les deux branches de test remplacent la même ligne, initialement 0, par 6 et 9. Git accepte l'avancement vers 6 et refuse le push divergent vers 9, code 1 et motif `non-fast-forward`. Le dépôt bare reste à la pointe attendue. `git merge-tree` confirme le conflit sans fusion. `git read-tree -m` matérialise les trois entrées dans l'index du premier arbre sans remplacer le fichier de travail. Le statut observé est `UU shift.txt`.

**OBSERVÉ · module main** · Dans `stages.unresolved`, l'aperçu du candidat portant la valeur 1 passe puis l'acceptation réussit. La remise elle-même est refusée pour index non propre. La branche, HEAD, les trois entrées non résolues, le contenu de travail, l'historique et la pointe locale de référence sont identiques avant et après. **VÉRIFIÉ DANS LE CODE** · La garde générique `requireCleanIndex` (`local_delivery.nim:461–464,863–864`) précède la création de branche. Le message ne distingue pas un conflit d'une simple modification déjà indexée.

**OBSERVÉ · contre-épreuve** · Le banc choisit explicitement la version 6 et enregistre la résolution dans l'index. Le module reçoit le même candidat et le même oracle. `stages.resolved` montre une remise vérifiée puis un retour par commit compensatoire. L'identité Git de l'arbre revient à celle de la version 6 et le dépôt bare reste intact. Le banc effectue ensuite lui-même un revert du changement 6 sur la branche de test initiale, puis un push local. L'arbre final est celui de la base et l'historique conserve les trois commits. Les opérations de push, de résolution et de revert du banc ne qualifient aucune intégration distante du produit.

## NF2 · CLI native et rejeu

**OBSERVÉ** · [versions_nf2.json](../results/versions_nf2.json) contient scripts de rejeu, commandes, événements, reçus, codes, contrôles et état final. Dans les arguments enregistrés, `/work` désigne la racine temporaire matérialisée par le banc. La sonde ajoute `--root:<TMP>/control`. Un fichier Python décale un entier. Le contrôle visible porte sur 0, puis l'oracle externe exerce l'entrée installée `bin/app` sur trois autres entiers dans un dossier de travail distinct. V00 qualifie cet oracle sur une addition de 1 et une mutation de 2. Les séries suivantes ont des objectifs distincts. Un verdict de rejet attendu compte comme une protection vérifiée, pas comme un logiciel livré.

| Cas | Observation | Diagnostic |
|---|---|---|
| V01–V04 | Plafond nul, dépôt Git avec suivi modifié et fichier non suivi importés. Livraison et exécution correctes. V03, répétition à commande, entrée et source identiques, reçoit code 2 et conflit d'idempotence. | Les deux fichiers utilisateur sont préservés, .git est exclu du paquet et la base Git reste intacte. |
| V05–V10 | Seconde extraction sur destination existante refusée. L'amendement produit le décalage 2, l'ancien paquet redonne 1. Amendement périmé bloqué. Archive altérée refusée. Le dossier exporté sans Git est importable. | En V08 une archive existe déjà pour la mission bloquée. La présence physique d'un paquet ne suffit donc pas à établir son admissibilité. |
| V11 | Quatre CLI distinctes, même projet et même parent vide. Un succès, trois refus à la clôture pour pointe différente. | La garde intervient après production et conditionnement. Ce test ne borne pas la dépense de calcul concurrente. |
| V12 | Quatre projets distincts sur le même registre local. Quatre missions terminées. | Aucun appel de modèle dans ce rejeu. Ne démontre ni adéquation des plafonds partagés aux émissions, ni équité. |
| V13 | Quatre CLI avec la même commande. Une seule ligne de mission, trois refus « Mission déjà active ». | Un refus d'accès concurrent n'est pas la restitution immédiate du reçu de la commande encore en cours. |
| V14 | Le même workflow à clés JSON triées, avec la même commande sans import, entraîne un conflit après première livraison. | Identité syntaxique plus stricte que l'équivalence sémantique voulue par la fiche 00A. |
| V15 | `guide.txt` est obligatoire dans le prompt, les obligations et les chemins du travail. Le codeur ne rend que `shift.py`. Le moteur scelle done et le guide manque à l'export. | **Faux succès de livraison**. L'hôte doit contrôler l'ensemble des sorties exigées, séparé de l'ensemble des écritures autorisées. |
| V16 | Une liste contenant la seule chaîne vide est admise comme inventaire d'obligations. | Défaut de validation, distinct d'une erreur de comportement du programme. |
| V17–V20 | Question puis réponse par amendement, exécution correcte. Rejeu sans import avec même commande et retour du reçu. Brief différent avec la même commande refusé. Nouvelle mission sur livraison précédente conservant les notes. | `integrity_check` renvoie ok, aucun défaut de clé étrangère, aucun envoi enregistré. |

**VÉRIFIÉ DANS LE CODE** · En V03, `src/nf.nim:68–74` recalcule le parent depuis la dernière livraison lorsqu'un dossier est fourni. Sans import, la commande antérieure restitue son parent original. En V14, `src/nf2/engine.nim:93–101` calcule l'identité sur la sérialisation JSON suivie du parent. `store.nim:96–108` refuse l'empreinte divergente. En V15–V16, `contracts.nim:156–195` valide le nombre d'obligations et l'appartenance de chaque chemin rendu au mandat. Aucun contrôle du guide lui-même n'est dérivé de cette liste. `engine.nim:250–258` marque le travail accompli et journalise les chemins du mandat, qui peuvent dépasser ceux réellement reçus. `store.nim:163–182` accepte un tableau de contrôles indépendants vide.

**PROPOSÉ** · Chercher la commande avant tout calcul du parent implicite. Vérifier l'empreinte canonique des entrées en conservant la préimage admise. Refuser les chaînes d'obligation vides. Exiger une preuve de chemin et de contenu par livrable annoncé, y compris après extraction. Garder les sorties facultatives distinctes. Les rejoueurs ne doivent jamais réémettre pour ces corrections.

### Deux risques supplémentaires sur les versions NF2

**OBSERVÉ** · [versions_boundaries.json](../results/versions_boundaries.json) V21 applique le même plan à trois versions. Avec l'argument `stop`, le contrat impose un retour applicatif 124 en moins de 1,5 s et aucune sortie. Le témoin correct respecte le contrat. Le mutant qui sort avec 3 est refusé puis bloqué faute de réponse de réparation. La version qui dort 30 s est acceptée après deux délais de 10 s, environ 20,14 s au total, puis exportée. La source Python extraite échoue au contrôle indépendant par expiration, comme à l'étalonnage. La preuve du paquet comporte `ok=true`, code attendu et observé 124. C'est un **faux succès** reproductible sur le chemin de vérification, avec les mêmes attentes pour les trois candidats, même si les tests sont fixés avant la génération.

**VÉRIFIÉ DANS LE CODE** · `runner.nim:4–40` retourne le statut de la commande GNU timeout. `contracts.nim:84` accepte la plage 0–125. `buildtools.nim:89–95` compare le code à celui demandé sans distinction de provenance. **PROPOSÉ** · Séparer fin applicative, signal, expiration, sortie tronquée et panne de lancement dans `Observation`. Ne pas simplement interdire le code 124, qui est légitime dans le témoin. Exiger les trois verdicts à l'exécution et à l'export, puis éprouver la troncature et le code 125.

**OBSERVÉ** · En V22, après export initial, le banc modifie le fichier ordinaire `published/source/retained.txt` de la version courante. Une nouvelle mission déclare seulement le chemin du programme. Le fichier supplémentaire passe de `v1` à `changed` dans le nouveau paquet, sans avis de divergence. L'ancienne archive est inchangée. **VÉRIFIÉ DANS LE CODE** · Le parent sert de répertoire source à `nf.nim:67–71` puis est relu par `engine.nim:83`. **INFÉRÉ** · Un répertoire présenté comme base de version et éditable localement ne justifie pas une continuité de preuve. **PROPOSÉ** · Vérifier l'identité du parent à la relecture. En cas d'écart, créer un brouillon ou demander une importation explicite.

## Limites de comparaison

**OBSERVÉ** · Le banc Git indépendant initialise un dépôt bare local, y pousse une branche par protocole fichier, crée un worktree et deux évolutions divergentes, observe un conflit par `git merge-tree` sans fusion et effectue un revert sur le dépôt jetable. Les lignes `git_witness` n'accordent aucun point au moteur. **ABSENT** · La CLI NF2 ne pilote ni commit, ni synchronisation, ni fusion Git (`nf.nim:4–13,50–99`). **NON TESTÉ** · Résolution de conflit par agent, rapprochement Git après perte de processus dans le mode journalisé de main, restauration de métadonnées étendues, publication distante et GitHub. Les interfaces étant différentes, aucun taux agrégé compétitif n'est calculé à partir de cette annexe.
