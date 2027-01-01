# Missions de construction

[Sommaire](../README.md) · [Plan des phases](../21_IMPLEMENTATION_ROADMAP.md)

Une fiche est une unité d’attribution. Les chemins de production sont des cibles futures. Chaque fiche C dépend de A et B de sa phase et clôt l'intégration. L’absence de dépendance directe entre A et B autorise deux espaces privés après validation des ports communs. Distinguer parallèle de conception et parallèle d’écriture.

| Fiche | Mission | Dépendances | Lecture |
|---|---|---|---|
| [00A](00A.md) | Types, schémas et codecs | Fondation | [Contrats et persistance](../19_CONTRACTS_AND_STORAGE.md) |
| [00B](00B.md) | État et rejeu idempotent | 00A | [Contrats et persistance](../19_CONTRACTS_AND_STORAGE.md) |
| [00C](00C.md) | Baux et réservations | 00A + 00B | [Exécution et intégration](../06_EXECUTION_ENGINE.md) |
| [01A](01A.md) | Dialogue CLI minimal | 00C | [Du besoin au produit](../01_PRODUCT_VISION.md) |
| [01B](01B.md) | Compilateur isolé | 00C | [Production d’applications Nim](../09_NIM_GENERATION.md) |
| [01C](01C.md) | Première boucle de livraison | 01A + 01B | [Preuves et contrôles](../11_QUALITY_ENGINE.md) |
| [02A](02A.md) | Clauses et hypothèses | 01C | [Compilation de l’intention](../03_INTENT_COMPILER.md) |
| [02B](02B.md) | Compilation du plan | 02A | [Planification adaptative](../04_PLANNING_ENGINE.md) |
| [02C](02C.md) | Révisions et sous-plans | 02A + 02B | [Planification adaptative](../04_PLANNING_ENGINE.md) |
| [03A](03A.md) | Adaptateur de modèle unique | 02C | [Fabrique des harnais](../05_AGENT_FACTORY.md) |
| [03B](03B.md) | Contexte versionné | 02C | [Contexte et mémoire](../07_CONTEXT_AND_MEMORY.md) |
| [03C](03C.md) | Composition du harnais | 03A + 03B | [Fabrique des harnais](../05_AGENT_FACTORY.md) |
| [04A](04A.md) | Catalogue et verrou | 03C | [Bibliothèque de supports](../08_SUPPORT_LIBRARY.md) |
| [04B](04B.md) | Recettes de base Nim | 04A | [Production d’applications Nim](../09_NIM_GENERATION.md) |
| [04C](04C.md) | Diagnostic de compilation | 04A + 04B | [Production d’applications Nim](../09_NIM_GENERATION.md) |
| [05A](05A.md) | Matrice de preuves | 04C | [Preuves et contrôles](../11_QUALITY_ENGINE.md) |
| [05B](05B.md) | Revue et polarité | 05A | [Revue et réparation](../12_REVIEW_AND_REPAIR.md) |
| [05C](05C.md) | Récupération bornée | 05A + 05B | [Revue et réparation](../12_REVIEW_AND_REPAIR.md) |
| [06A](06A.md) | File des tâches prêtes | 05C | [Exécution et intégration](../06_EXECUTION_ENGINE.md) |
| [06B](06B.md) | Candidats privés et intégration | 06A | [Exécution et intégration](../06_EXECUTION_ENGINE.md) |
| [06C](06C.md) | Pannes et reprise | 06A + 06B | [Contrats et persistance](../19_CONTRACTS_AND_STORAGE.md) |
| [07A](07A.md) | Liaison native et fenêtres | 06C | [Studio natif en Nim](../16_NATIVE_STUDIO.md) |
| [07B](07B.md) | Recette de persistance | 06C | [Production d’applications Nim](../09_NIM_GENERATION.md) |
| [07C](07C.md) | Parcours graphique métier | 07A + 07B | [Preuves et contrôles](../11_QUALITY_ENGINE.md) |
| [08A](08A.md) | Aperçu de candidat | 07C | [Exécution et livraison](../13_RUNTIME_AND_DELIVERY.md) |
| [08B](08B.md) | Conditionnement Linux | 07C | [Exécution et livraison](../13_RUNTIME_AND_DELIVERY.md) |
| [08C](08C.md) | Export et retour arrière | 08A + 08B | [Exécution et livraison](../13_RUNTIME_AND_DELIVERY.md) |
| [09A](09A.md) | Service et transport | 08C | [Contrats et persistance](../19_CONTRACTS_AND_STORAGE.md) |
| [09B](09B.md) | Partage équitable | 08C | [Serveur multiprojet](../18_MULTIPROJECT.md) |
| [09C](09C.md) | Sauvegarde restaurable | 09A + 09B | [Serveur multiprojet](../18_MULTIPROJECT.md) |
| [10A](10A.md) | Coque Studio et projets | 09C | [Studio natif en Nim](../16_NATIVE_STUDIO.md) |
| [10B](10B.md) | Éditeur et langage Nim | 10A | [Studio natif en Nim](../16_NATIVE_STUDIO.md) |
| [10C](10C.md) | Assistant en contexte | 10A + 10B | [Studio natif en Nim](../16_NATIVE_STUDIO.md) |
| [11A](11A.md) | Graphe natif | 10C | [Gestionnaire graphique](../17_WORKFLOW_EDITOR.md) |
| [11B](11B.md) | Publication du workflow | 10C | [Gestionnaire graphique](../17_WORKFLOW_EDITOR.md) |
| [11C](11C.md) | Pilotage en cours de mission | 11A + 11B | [Gestionnaire graphique](../17_WORKFLOW_EDITOR.md) |
| [12A](12A.md) | Contrat des profils | 11C | [Extension multilangage](../10_LANGUAGE_PACKS.md) |
| [12B](12B.md) | Profils historiques | 12A | [Extension multilangage](../10_LANGUAGE_PACKS.md) |
| [12C](12C.md) | Extension par pile | 12A + 12B | [Extension multilangage](../10_LANGUAGE_PACKS.md) |
| [13A](13A.md) | Comparaison appariée | 12C | [Qualification expérimentale](../20_BENCHMARKS.md) |
| [13B](13B.md) | Comptabilité complète | 12C | [Coût par application réussie](../15_ECONOMICS.md) |
| [13C](13C.md) | Qualification et décision | 13A + 13B | [Qualification expérimentale](../20_BENCHMARKS.md) |

## Contrat de remise

1. Lire la fiche et le contrat du chapitre référencé, puis la [frontière de persistance](../19_CONTRACTS_AND_STORAGE.md). Figer le test négatif et le témoin correct avant l’implémentation. Utiliser la simulation de fournisseur hors ligne.
2. Une copie de travail isolée par implémentation concurrente. Préparer `build/` localement et les adaptateurs de test requis. Employer les pins qualifiés par chemin Nimble. Les commandes de fiche sont les points d'entrée minimaux à créer.
3. Exécuter le test ciblé et la suite hors ligne complète applicable, puis les témoins T1 à T3 et le corpus de régression dès le raccordement des contrats. Si une suite requise manque, documenter la lacune et ne pas annoncer la qualification. Les assertions antérieures restent intactes.
4. Livrer dans `docs/deliveries/<fiche>.md` un reçu avec SHA, diff de contrats, fichiers concernés, versions, empreinte du binaire, commandes, nombres de tests par statut, limites, coût et procédure de repli.
5. Le vérificateur indépendant inspecte d'abord les assertions et les oracles, puis reproduit les témoins positifs et négatifs. Aucune fusion automatique. Les scripts de test ne possèdent aucun droit d'émission payante.
