# 07 · Contexte et mémoire

[Sommaire](README.md) · Index, sélection, cache et invalidation

## Séparer ce qui a une durée de vie différente

| Niveau | Contenu | Source de vérité et durée |
|---|---|---|
| Tentative | Extraits lus, erreurs récentes, hypothèse courante | Session privée, expirable à la fin de la tentative |
| Mission | Exigences, décisions, contrôles et fragments vérifiés | Journal de mission, révisions conservées pour le rejeu |
| Projet | Carte des modules, conventions, contrats et décisions acceptées | Instantané versionné, invalidation sur changement |
| Catalogue partagé | Recettes génériques qualifiées et coûts agrégés | Promotion explicite après anonymisation et tests hors mission |

Les souvenirs générés par l’agent portent le statut `proposed`. Une observation attribuée et reproductible peut les confirmer. Un extrait de conversation ne modifie ni une permission ni une règle métier. Les fichiers d'un autre projet ne sont jamais des résultats de recherche implicites.

## Cartographie progressive

À l’ouverture d’un dépôt, prendre un instantané de la racine autorisée. Indexer manifestes Nimble, configurations de compilation, points d'entrée, imports, interfaces exportées, migrations, tests et sous-projets. Prioriser les commandes documentées par le projet. Capturer le résultat des contrôles initiaux pour attribuer les régressions. Aucun script de découverte provenant du dépôt n’est exécuté sur l’hôte de contrôle.

Commencer par les chemins et le texte local. Construire le voisinage des symboles cités et des diagnostics. Les relations résultant de macros, d’imports conditionnels ou de fichiers générés restent incertaines avant confirmation par la chaîne d'outils. Une incertitude sur une dépendance élargit l'invalidation. Un index vectoriel devient une expérience ultérieure si la recherche locale manque des informations utiles.

## Assemblage du contexte d’une décision

```text
available = fenêtre - réserve_de_sortie - coût_des_outils - marge
pinned = objectif_actif + contraintes + autorisations + port_attendu
         + source_de_l'échec + consignes_applicables
si tokens(pinned) > available
  découper le travail ou choisir une fenêtre suffisante
sinon
  fusionner les fragments identiques par version et intervalle
  classer les candidats avec H07
  ajouter les extraits complets compatibles dans la capacité restante
  mesurer la requête réellement sérialisée par le courtier
  réserver sur la borne admise, puis transmettre
```

Un fragment garde chemin, version, plage, origine, confidentialité, motif et coût estimé. Une référence vers un artefact lisible remplace une longue trace. Préserver le premier diagnostic causal, la commande, les versions et le statut final. Un résumé ne remplace jamais une sortie exacte utilisée comme oracle.

### Exemple chiffré

Fenêtre de 16 384 tokens, sortie réservée de 3 072, schémas d’outils de 1 024, marge de 512. Il reste 11 776 tokens. Le noyau obligatoire en prend 3 200. La sélection dispose donc de 8 576 tokens. Un log de 9 000 tokens est remplacé par ses diagnostics attribués et une référence. Si le contrat seul dépasse 11 776, la requête est refusée avant émission avec demande de découpage.

## Caches et invalidation

| Objet | Clé minimale | Invalider notamment lorsque |
|---|---|---|
| Carte de symboles | Projet, arbre, analyseur et options | Import ou condition de compilation change |
| Lecture | Projet, droits, empreinte du fichier, intervalle | Droit retiré ou fragment changé |
| Compilation | Cible, image d’outils, dépendances, options et sources transitives | Lecture inconnue, nouvelle macro, nouveau fichier découvert |
| Contexte | Profil, versions d’entrées, outils, politique et modèle | Contrat ou droit modifié |
| Preuve locale | Arbre, règle, environnement, oracle et jeu de données | Tout changement pertinent ou qualification de livraison |

Les caches de candidats et les bases d'essai mutables restent privés. Un résultat de modèle conservé est utilisable pour un rejeu instrumenté avec le droit approprié. Il ne réactive pas un outil. Mesurer tokens facturés, relectures, omissions, demandes d'extension et erreurs attribuées à un fragment périmé.

**Contre-épreuve.** L’agent lit que `config.nims` est absent. Un autre le crée. La clé de compilation change même si aucun fichier Nim précédemment lu n’a changé. Vérifier aussi qu'un extrait mis en cache cesse d'être servi immédiatement après retrait du droit.

Sources · [dépendances enregistrées dans Skyframe](https://bazel.build/reference/skyframe), [assemblage SDK](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/context/task_assembler.nim), [rappel de lecture](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/context/read_recall.nim).

---

[← Exécution et intégration](06_EXECUTION_ENGINE.md) · [Sommaire](README.md) · [Bibliothèque de supports →](08_SUPPORT_LIBRARY.md)
