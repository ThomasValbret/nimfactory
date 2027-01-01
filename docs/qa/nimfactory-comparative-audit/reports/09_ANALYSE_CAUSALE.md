# 09 · Pourquoi un essai échoue

main `10a1b48c9404950ad531e198e226d9785a709b24` · nimfactory2 `c61d726e381c71d4dfe236f7a147155abde94ab5`

Les identifiants de mission renvoient à [comparison.csv](../results/comparison.csv) et au JSON individuel indiqué dans evidence. Les entrées live ont un fichier homonyme dans evidence/sanitized-traces. Coûts estimés en micro-USD, à distinguer du coût de correction. Les causes immédiates sont **OBSERVÉES**. Les mécanismes de code sont **VÉRIFIÉS DANS LE CODE**. Les corrections et leurs tests sont **PROPOSÉS**.

## C1 · Le plan peut interdire sa propre exécution

main standard, live_main_openai_D1_pairs_1, 7 059, et _2, 4 973. Dans le premier plan, un budget d'une itération et d'un outil accompagne le codeur. Celui-ci cherche main.py, puis le SDK arrête la boucle. Dans le second, un profil sur le vérificateur déterministe provoque un refus avant le code. L'hôte laisse un modèle décrire le budget d'exécution et des propriétés techniques qu'il connaît déjà. L'arrêt est cohérent avec les limites. C'est l'admission du couple mandat et limites qui est insuffisante. Voir project/deterministic_step.nim:8–12, adapters/nimagent/agent_builder.nim:277, vendor/NimAgentLibrary/src/nimagent/core/private/execution_loops.nim:655.

| [Réinjection locale des deux plans live](../results/counter.json) | Plan 1 | Plan 2 |
|---|---|---|
| Original puis recherche simulée si admis | limite au premier pas | profil de vérificateur interdit |
| Retrait du profil du seul vérificateur | déjà absent | limite au premier pas |
| Même préparation et 4 itérations, 1 outil | refus de workCreate | même refus |
| Même préparation et 4 itérations, 4 outils | done et oracle vert | done et oracle vert |

Les demandes d'outil et la réponse de code suivantes sont imposées par le banc. Ce contrôle causal ne prédit pas la prochaine réponse réelle. Laisser l'hôte choisir une politique de rôle, proposer une sortie directe quand le plan ne permet pas de boucle, puis vérifier que le refus subsiste si une permission est réellement interdite. Ne jamais augmenter un plafond opérateur en silence.

## C2 · Confusion entre précision à demander et programme à livrer

compact_main_openai_E_wait_1, 15 923. La demande impose deux réponses préalables. Le plan, puis main.py, traitent les questions comme le texte à imprimer. La CLI annonce done sans question facultative active. Le modèle a mal placé l'interaction, les contrôles d'exécution confirment cette erreur commune. Le chemin interactif typé existe pourtant dans le compositeur. NF2 attend, demande la valeur manquante après la première réponse et livre après la deuxième. Contre-épreuve obligatoire après correction, rendre impossible tout effet d'écriture tant que le choix exprimé comme bloquant reste ouvert, y compris si un plan prétend y répondre par un programme.

## C3 · Une compilation verte peut masquer une architecture dégradée

live_nimfactory2_openai_D2_go_1, 6 006. D2_go en rejeu donne undefined: plus alors que l'oracle compile les deux fichiers. nf2/buildtools.nim:18–21 passe uniquement le point d'entrée au compilateur. La réparation déplace la fonction dans ce fichier et laisse seulement package main dans plus.go. Répétitions 2 et 3 identiques quant à l'écart. Le moteur confirme 13 après extraction sans contrôler le lieu de définition. Les trois D6_patch donnent le bon résultat mais les éditions 1 et 3 (8 336 et 9 334) dupliquent les calculs dans main.py. Rendre les contraintes d'architecture exécutables, notamment par graphe d'import, inspection des symboles et remplacement contrôlé du fournisseur d'une fonction. Contre-épreuves plus.go vide, module inutilisé, fichier homonyme dans un autre sous-dossier. Le même objectif Go échoue avant livraison chez main. Aucun succès de référence à attribuer par défaut à ce dernier.

## C4 · Le test attend un état que le lanceur ne crée pas

special_nimfactory2_openai_D6_migration_1, 43 696. La sonde migrate_v1_on_first_access attend la valeur d'un fichier v1 dans un répertoire neuf. Le contrat de sonde exprime une séquence de processus, sans installation d'un fichier initial hors application. Les cases 2 et 3 sont bloquées à la revue. Pour la première, [quatre réponses de code](../results/salvage.json) passent les cas secrets, la vérification physique de v2 et le refus sans destruction de deux fichiers invalides. Le moteur a modifié trois fois une implémentation déjà correcte au regard du banc. Voir nf2/contracts.nim:68–94 et buildtools.nim:78–95. Introduire un état initial typé et immuable, puis distinguer test impossible, test contesté et faute du programme avant de payer une réparation. Contre-épreuve migration qui perd les clés à zéro ou remplace silencieusement le document endommagé.

Pour main, D3_stock en réponse imposée invalide l'identité de l'arbre quand stock.db apparaît. Sur compact_main_openai_D3_stock_1, 47 010 et 16 appels aboutissent à une révision équivalente. Ne pas attribuer automatiquement ces deux refus au même événement. Isoler le répertoire de données de l'arbre scellé et vérifier toute écriture dans les sources. Refuser inversement une application qui persiste en mémoire vive uniquement.

## C5 · Le contrat et l'oracle se trompent ensemble

F_constant, F_visible et F_exit donnent done des deux côtés. L'entrée supplémentaire F_explicit suffit contre la constante. NF2 déclare « independent » les cas reçus par --oracle qui sont montrés au planificateur (engine.nim:153–217) et autorise une liste vide à la clôture (store.nim:163–183). Ils ont une origine extérieure, sans être aveugles. Un contrôle de fumée ne remplace pas un test de fonctionnalité. [V15](../results/versions_nf2.json) omet guide.txt et [V21](../results/versions_boundaries.json) accepte un processus expiré. Sur main, [la sonde de règle héritée](../results/main/native-recipe.json) donne 9 fausses acceptations et un faux refus sur 20 observations appariées. Une attente textuelle ancienne supprime des blancs alors que command_case les distingue. Vérifier la parité octet par octet entre toutes les voies, sans modifier rétrospectivement les exigences.

## C6 · Ce qui échappe à une sonde CLI

special_nimfactory2_openai_D4_http_1, 13 572. Le programme satisfait --check et le démarrage. HTTP et le clic réel fonctionnent. En mode déconnecté l'interface garde l'ancienne valeur. Une balise div avait aussi trompé le premier sélecteur. La seconde sonde lit le texte visible et confirme la faute fonctionnelle. Le bouton GTK inerte en rejeu offre une autre contre-épreuve. Exiger une transition après événement, une panne, puis une observation de persistance sur l'export. Le vrai GTK live réussi empêche d'inférer que le moteur ne sait jamais câbler le bouton.

## C7 · L'invalidité peut venir du banc

Le texte D1_binary autorise un complément binaire. L'oracle de réordonnancement n'explique pas à lui seul la qualité. D1_order lève l'ambiguïté. La réponse NF2 omet les octets de sortie, le réviseur le voit, puis le champ texte contient un NUL interdit. Le modèle live ne peut proposer stdoutHex avec le schéma de broker.nim:19–26, même si contracts.nim:80–93 accepte l'ancien format en rejeu. Sur main, le simulateur avait gardé un blanc final dans les buts de quatre missions. Les exécutions clean_* changent uniquement cette forme et retrouvent deux succès. Les erreurs d'outillage du bac (CA, awk, ccache), le sélecteur HTML et les reprises sont conservés dans les annexes. Une relance verte n'efface pas un premier échec.

## C8 · Transactions et interface

Lecture croisée dans [05](05_SECURITE_ET_RESILIENCE.md), [07](07_STUDIO_ET_WORKFLOWS.md) et [l'annexe de destination](annexe_versions.md). Les défauts reproductibles sans modèle coûtent zéro appel réel. Les premiers événements anormaux sont la réservation non sérialisée, le changement de sélection sans changement de brouillon, une règle CSP incompatible avec le rendu du graphe, la décision qui attend sa propre fin et le calcul d'une identité qui omet un bit exécutable. Les tests de non-régression associés constituent les premiers lots. Sur compact_main_openai_D1_pairs_1, 19 486, la recette du plan fait aussi d'un fichier de test inventé une condition de remise. Le candidat fonctionnel doit être préservé pendant la révision de ce conflit, sans supprimer une obligation utilisateur.
