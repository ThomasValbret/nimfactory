# 05 · Fabrique des harnais

[Sommaire](README.md) · Rôles, SDK, outils, mandats et modèles

## Propriété de la boucle

NimFactory décide quel travail proposer, sur quelle base et avec quelles preuves. NimAgentLibrary assemble la session d’agent et applique sa chaîne de contrôle des outils. Le seul chemin d’inférence est `BrokerPort`. Le fournisseur injecté dans la session délègue à ce port. Chaque tour physique, y compris les corrections de format, possède sa réservation indépendante. Aucun fournisseur secondaire caché, aucune invocation directe de `registry.callTool`.

Un harnais est la configuration concrète d'un agent pour une tentative. Il se reconstruit avec les mêmes versions sans réémettre les appels précédents. Une session, ses objets mutables et ses outils appartiennent à une seule tentative.

| Profil | Déclencheur | Entrées minimales | Sortie admise et limite |
|---|---|---|---|
| Analyste | Interprétation non couverte | Brief, citations, décisions ouvertes | Clauses et ambiguïtés, aucune écriture |
| Architecte | Plusieurs interfaces inconnues | Obligations et contraintes | Contrats proposés, aucune migration |
| Planificateur | Graphe non couvert | Ports, capacités, exemples courts | Patch de plan sans ligne de commande libre |
| Développeur Nim | Feuille prête | Interface, fichiers ciblés et exemple | Candidat privé, diagnostics locaux |
| Spécialiste GTK ou SQL | Risque ou échec précis | Sous-contrat et contre-exemple | Conseil ciblé ou travail autorisé séparément |
| Testeur | Propriété sans contrôle connu | Obligation et exemples | Proposition de cas dans un espace distinct |
| Réviseur | H09 ou risque impératif | Diff, contrat et résultats observables | Défaut reproductible ou absence de constat |
| Réparateur | Cause isolée | Candidat, diagnostic court, invariant | Un changement et son effet prédit |
| Intégrateur | Conflit non résolu mécaniquement | Deux versions et contrat | Proposition de résolution privée, sans droit de livrer |

### Construction d’un harnais

1. Choisir le profil homologué pour le langage et l’opération. Vérifier les capacités du modèle sur ce type de sortie et sur le protocole d’outils utilisé. Intersecter les droits demandés avec le mandat, la politique du projet et le confinement réellement disponible.
2. Assembler le contexte de [Contexte et mémoire](07_CONTEXT_AND_MEMORY.md). Insérer la source des obligations, le contrat de sortie et les interdictions dans la partie obligatoire. Un skill ne peut pas augmenter les droits.
3. Construire une session sans identifiant fournisseur exploitable dans l'espace candidat. Monter les outils de lecture, d'édition et de commande selon le profil. Pour un projet neuf, déclarer les chemins créables. Pour un dépôt existant, exiger la préimage ou la version.
4. Sélectionner la stratégie d’édition avant le tour. Modification ponctuelle avec ancre unique → édition exacte. Changements groupés → patch contrôlé. Références de lignes qualifiées → édition par lignes avec empreinte. Refus de préimage → nouvelle lecture ciblée.
5. Réserver à chaque envoi. Réceptionner un résultat typé `candidate, proposal, needInput, blocked, failed`. Vérifier la révision, les chemins effectivement touchés et l’usage physique. Le verdict de l’agent ne clôt pas la mission.

### Exemple de mandat minimal

```text
Rôle       Développeur Nim, tentative C-1
Besoin     R2, décider si deux occupations d'une table se chevauchent
Lecture    domain/types.nim@base, contrat public de A
Écriture   domain/time.nim
Invariant  Les intervalles contigus sont compatibles
Outils     Lecture ciblée, édition, contrôle nim.unit du profil
Sortie     Référence du candidat et diagnostic observé
Arrêt      Contrôle exécuté ou anomalie du contrat documentée
```

La consigne apporte un fait et une tâche. Les exemples privés de l'oracle final restent hors du contexte. Une délégation de spécialiste est une nouvelle unité bornée par le même parent. V1 autorise un niveau de délégation et aucun enfant ne peut élargir le périmètre.

## Raccordement au SDK

| Primitive à qualifier | Usage retenu | Vérification locale obligatoire |
|---|---|---|
| [Composition explicite](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/docs/agent_composition.fr.md) | Session et profils par tentative | Deux sessions simultanées sans partage de fichiers ni de journal |
| [bindWorkTools](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/tools/work_tools.nim) | Famille d'édition exclusive | Fichier hors mandat refusé avant mutation |
| [Confinement](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/tools/confinement.nim) | Calculer puis contrôler le backend actif | Absence de backend ou retrait des droits bloque l’effet |
| [Vérificateur d'objectif](https://github.com/ThomasValbret/NimAgentLibrary/blob/7d8af1aa3ead10208aec5b5240f386e64a3aacd9/src/nimagent/workspace/goal_verifier.nim) | Arrêter la boucle locale | Succès SDK et oracle final rouge laissent la mission ouverte |

### Qualification de la fabrique

Construire le profil avec un fournisseur simulé. Produire deux appels d'outil et trois générations, dont un retour tardif après annulation. Attendre trois autorisations et trois écritures d'usage, aucune promotion tardive. Répéter avec un outil refusé, un contexte indispensable trop long et un profil non reconnu. Le manifeste lie SHA SDK, binaire, profil, outils, politique et résultats. Le même numéro Nimble sur deux révisions ne vaut pas homologation.

---

[← Planification adaptative](04_PLANNING_ENGINE.md) · [Sommaire](README.md) · [Exécution et intégration →](06_EXECUTION_ENGINE.md)
