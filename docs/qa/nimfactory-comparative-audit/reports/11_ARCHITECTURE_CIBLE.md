# 11 · Un moteur simple, des garanties communes et des extensions optionnelles

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

**PROPOSÉ** · Construire une tranche verticale à partir du chemin court NF2. Garder main en service sur les dépôts existants et chez les utilisateurs d'autres fournisseurs jusqu'à parité constatée. Ne jamais avoir deux autorités pour une même publication, même pendant la transition.

## Autorités et flux

~~~text
 CLI ─┐
 GTK ─┼─ commandes versionnées ─ service de projet local ─ événements ─ vues
 Web ─┘                              │
                             registre SQLite
                       demandes, baux, pointes, effets
                                    │
              résolution du brief → obligations → plan admis
                    │                    │
                clarification       ordonnanceur prêt
                                   /        |         \
                          déterministe   schéma    agent outillé
                                   \        |         /
                            intégration sur base figée
                                    │
                         contrôle indépendant par profil
                                    │
                         extraction ou worktree neuf
                                    │
                        contrôle cible → reçu → promotion
~~~

Compiler un seul exécutable de service et des clients légers. En local, l'API peut rester un appel Nim et le registre un fichier par espace. Activer le service distant après authentification, droits par projet et reprise des événements. Les agents et le code généré n'ouvrent jamais le registre. L'interface projette un état et ne recalcule jamais un verdict.

| Contrat à versionner | Champs et invariants | Autorité |
|---|---|---|
| ProjectCommand | workspace, project, run, command_id, expected_revision, payload canonique, acteur, droits. Recherche du reçu avant toute lecture de la pointe mobile | Service de commandes |
| BriefRevision | texte original, réponses, hypothèses révocables, parents et diff signé par l'acteur. Une question bloquante interdit les effets | Pilote ou délégation explicite |
| Obligation | id stable, clause source, portée, gravité, critère exécutable ou arbitrage humain, preuve attendue. Aucune suppression implicite | Compilateur d'intention et validateur de couverture |
| WorkGraph | objectifs, DAG, hiérarchie, producteurs et types de ports, versions, ensembles de lecture et d'écriture. Les boucles exigent une borne et une sortie | Compilateur de plan unique pour texte, recette et édition |
| TaskLease | base, epoch, droits expirables, limites, id d'effet et détenteur. Réponse tardive conservée pour le coût, interdite d'intégration | Ordonnanceur |
| ModelRequest | rôle, modèle résolu, version de prompt, contrat de sortie, plafond, prix, confidentialité, hash du corps hors authentification | Courtier et registre de budget |
| ChangeSet | base, opérations sur chemins relatifs, modes, ressources binaires par empreinte, hunks conditionnels, manifeste complet après intégration | Intégrateur et adaptateur Git |
| CheckSpec | prémisses, fichiers de départ, processus ou service, entrées binaires, observables attendus, délai, origine, confidentialité | Service de qualification indépendant |
| Observation | empreintes du candidat, environnement, dépendances, oracle et cible, sortie brute bornée, cause de terminaison, instant et expiration | Runner isolé, jamais le modèle |
| ReleaseReceipt | obligations satisfaites ou manquantes, provenance, modes, archive, cible, commit attendu, compensation, coût et empreinte du reçu | Service de remise associé au registre |

**INFÉRÉ** · La réduction du contexte et des formats concurrents devrait réduire les échecs de parseur. Le rapport 06 mesure une différence entre produits entiers. Il n'isole pas causalement l'économie du futur moteur.

## Choisir une stratégie par tâche

1. **Déterministe** quand les entrées sont typées et l'issue calculable. Exemple, construire un graphe depuis une recette validée, appliquer un correctif borné, compiler, extraire, contrôler un port et calculer un prix. Aucun jeton. Refuser avant réservation les exigences sans profil ou sans moyen de décision.
2. **Inférence structurée** pour traduire une intention délimitée, produire quelques fichiers ou un correctif sur un contexte intégralement disponible. L'hôte complète les valeurs techniques, vérifie le contrat et peut demander une seule correction de format motivée. Le modèle ne décide ni de ses autorisations ni du prix ni de la valeur d'une preuve.
3. **Agent outillé** lorsque l'action dépend d'informations à découvrir. Un spécialiste lecteur cherche les contrats d'interface, le codeur reçoit une portée limitée et un relecteur indépendant n'intervient que sur un désaccord précis. Les trois rôles peuvent être séquentiels. Promouvoir vers ce mode uniquement si la donnée manquante, l'outil, le coût marginal et la condition d'arrêt sont connus.

Enregistrer le choix et la raison dans la trace. Mesurer, sur objectif et modèle identiques, la probabilité de réussite externe, le coût de tous les refus et les régressions. Si un mode simple échoue à cause d'un test impossible, corriger la prémisse avant d'envisager plus d'autonomie. Le comportement observé de D6_migration et le jeu de plans dans counter.json imposent cette distinction.

## État durable, argent et reprise

* SQLite local en WAL. Une transaction enregistre la commande unique, la révision, le bail, la réservation et l'effet à envoyer. Décompter les réservations concurrentes avant émission. Ne pas garder la transaction ouverte pendant le réseau. Un seul service possède le budget commun. Le journal de transport sépare prepared, envoyé si observable, réponse reçue, réglé, inconnu et rejeté avant envoi.
* Un effet externe sans accusé reste inconnu. Ne pas promettre exactement une exécution d'une API qui ne garantit pas l'idempotence. Rapprocher avec une référence fournisseur ou un acte humain. Enregistrer toute réponse même si le bail n'est plus valide. Conserver un événement de règlement indépendant du droit d'appliquer la réponse.
* Écrire les objets immuables par contenu. Un point de reprise identifie tâches, observations, versions de dépendances et périmètre des résultats valides. Une modification recalcule la fermeture des dépendances touchées. Ne réutiliser une preuve que si les entrées, la commande, la version du runner, les droits et la cible sont identiques. Une note de mémoire ne peut jamais satisfaire une obligation.
* Intégrer deux changements sur la même base seulement si ni écritures ni lectures ne se contredisent. Deux éditions successives du même fichier exigent un ordre et une révision de base. Conserver les fronts indépendants en cas d'échec local. Échec central, interruption du cône dépendant puis révision ciblée. Le nombre de travailleurs est un maximum soumis au budget, à la mémoire et aux verrous de destination.
* Le conditionnement produit un objet non promu. Vérifier l'extraction, préconditionner la destination, installer sur une cible de préparation, vérifier la cible effective, puis promouvoir par comparaison de pointe et enregistrement du reçu. En cas de coupure, réconcilier matériel et registre avec les empreintes. Compensation limitée aux fichiers encore possédés. Un échec de compensation exige l'intervention de l'opérateur.

## Garanties opérationnelles

**PROPOSÉ** · Commencer par des runners Linux locaux et des profils optionnels. Compiler sans réseau avec dépendances épinglées préparées séparément. Monter la base en lecture seule, donner des volumes de sortie et de données jetables distincts. Limiter CPU, mémoire, processus, sortie, nombre de fichiers et durée de tout le groupe. Aucune clé d'inférence dans le worker. Le navigateur et l'accessibilité pilotent les applications depuis l'extérieur. Les profils GUI, HTTP et migration décrivent démarrage, signal de disponibilité, séquence, redémarrage, inspection physique et arrêt vérifié. Signer les reçus si la frontière de confiance dépasse un processus ou une machine.

NimAgentLibrary reste derrière un port optionnel de session, d'outils et de contexte. Le composant de production n'accède à aucun outil sans le contrôle de l'hôte. nimgraph devient candidat au contrôle de graphes complexes si l'essai de substitution respecte les transitions, la pause, les budgets et le rejeu. Aucun deuxième ordonnanceur en parallèle. Le serveur multi-utilisateur et les workers distants nécessitent une autorité de transactions adaptée au réseau et des identités courtes. Ne pas partager un fichier SQLite par montage réseau. Les migrations historiques se font par lecture seule, conversion versionnée et journal de différences, sans réémettre les missions.
