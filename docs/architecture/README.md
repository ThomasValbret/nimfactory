# NimFactory 2 · Dossier d’architecture

**Édition de travail du 1er janvier 2027 · 23 chapitres · 14 phases · 42 fiches de mission**

Concevoir un builder qui remet un logiciel utilisable à partir d’une demande ordinaire. Le serveur Linux conserve les projets, compile et vérifie. Studio est un éditeur natif en Nim. Le langage de création par défaut est Nim. Le logiciel livré s’exécute localement sans connexion permanente au builder.

**Décision essentielle.** L’unité de progression est le comportement de l’application que l’on peut désormais vérifier. Une mission simple peut atteindre la livraison avec une action et un oracle. Une application de gestion nécessite des contrats, des travaux concurrents et une validation du produit intégré. L’ordre de décision est fidélité, qualité, autonomie, délai puis coût complet par réussite.

> **Premier essai à faire construire.** Demander une CLI hexadécimale sans retour ligne. Refuser un premier candidat incorrect malgré son succès de compilation, faire corriger le défaut, extraire le paquet et tester l’exécutable en dehors du projet. Les [fiches F0 et F1](work-packages/README.md) et le [parcours détaillé](annexes/parcours.md) définissent ce premier jalon.

## Choisir une entrée

- **Direction produit.** Lire [Décisions fondatrices](00_MASTER_DOCUMENT.md), [Du besoin au produit](01_PRODUCT_VISION.md) puis [Coût par application réussie](15_ECONOMICS.md). Les décisions issues du mandat et les hypothèses techniques sont distinguées dans [Sources et arbitrages](22_SOURCES_AND_DECISIONS.md).
- **Architecte moteur.** Commencer par [Moteur et poste Linux](02_SYSTEM_ARCHITECTURE.md) et [Contrats et persistance](19_CONTRACTS_AND_STORAGE.md). Suivre ensuite le même exemple de R1 à R5 dans les chapitres 03, 04, 06, 11 et 12.
- **Agent d’implémentation.** Lire [Plan de construction](21_IMPLEMENTATION_ROADMAP.md) et la [première fiche](work-packages/00A.md), puis uniquement ses contrats et ses dépendances. Les cibles de fichiers y sont proposées pour la future branche d’implémentation.
- **Responsable qualité.** Relire [Qualification expérimentale](20_BENCHMARKS.md) et les [résultats par scénario](reference/cas.csv). Vérifier que les refus attendus restent séparés des échecs de construction. Consulter les [preuves de cette édition](annexes/verification.md).

## Index des chapitres

| N° | Document | Décision traitée |
|---|---|---|
| 00 | [Décisions fondatrices](00_MASTER_DOCUMENT.md) | Portée, responsabilités, alternatives et critères de révision |
| 01 | [Du besoin au produit](01_PRODUCT_VISION.md) | Contrat utilisateur, parcours et niveaux de finition |
| 02 | [Moteur et poste Linux](02_SYSTEM_ARCHITECTURE.md) | Processus, modules, flux et isolement |
| 03 | [Compilation de l’intention](03_INTENT_COMPILER.md) | Obligations, hypothèses, ambiguïtés et amendements |
| 04 | [Planification adaptative](04_PLANNING_ENGINE.md) | Choix du mode, sous-plans et compilation du graphe |
| 05 | [Fabrique des harnais](05_AGENT_FACTORY.md) | Rôles, SDK, outils, mandats et modèles |
| 06 | [Exécution et intégration](06_EXECUTION_ENGINE.md) | Ordonnancement, baux, parallélisme et reprise |
| 07 | [Contexte et mémoire](07_CONTEXT_AND_MEMORY.md) | Index, sélection, cache et invalidation |
| 08 | [Bibliothèque de supports](08_SUPPORT_LIBRARY.md) | Patterns, skills, recettes, outils et composants |
| 09 | [Production d’applications Nim](09_NIM_GENERATION.md) | Profils, compilation reproductible et génération |
| 10 | [Extension multilangage](10_LANGUAGE_PACKS.md) | Profils de piles et capacités déterministes |
| 11 | [Preuves et contrôles](11_QUALITY_ENGINE.md) | Couverture, qualité fonctionnelle et graphique |
| 12 | [Revue et réparation](12_REVIEW_AND_REPAIR.md) | Diagnostic, contre-épreuves, retour arrière |
| 13 | [Exécution et livraison](13_RUNTIME_AND_DELIVERY.md) | Aperçu distant, paquet Linux et export |
| 14 | [Heuristiques calculables](14_HEURISTICS.md) | Paramètres, formules, décisions et cas limites |
| 15 | [Coût par application réussie](15_ECONOMICS.md) | Comptabilité, arbitrage et rentabilité |
| 16 | [Studio natif en Nim](16_NATIVE_STUDIO.md) | Éditeur, IA contextuelle et reconnexion |
| 17 | [Gestionnaire graphique](17_WORKFLOW_EDITOR.md) | Édition, compilation, contrôle et accessibilité |
| 18 | [Serveur multiprojet](18_MULTIPROJECT.md) | Isolation, équité, exploitation et sauvegardes |
| 19 | [Contrats et persistance](19_CONTRACTS_AND_STORAGE.md) | API, schémas, états, transactions et événements |
| 20 | [Qualification expérimentale](20_BENCHMARKS.md) | Référence, transfert et critères de passage |
| 21 | [Plan de construction](21_IMPLEMENTATION_ROADMAP.md) | Lots, dépendances, livraison et retour arrière |
| 22 | [Sources et arbitrages](22_SOURCES_AND_DECISIONS.md) | Références commentées et décisions à réexaminer |

## Matrice de traçabilité

| Besoin | Preuve minimale | Contre-épreuve | Coût à suivre | Lot |
|---|---|---|---|---|
| Intention exacte | Octets attendus sur la version livrée | LF indésirable | Appels de cadrage et de réparation | F1–F2 |
| Décomposition | Graphe couvrant les obligations | Port homonyme ou jalon non résolu | Tours de planification | F2 |
| Harnais borné | Droits et coût attribué par émission | Retour tardif ou outil hors mandat | Tokens effectivement transmis | F3 |
| Réemploi | Arbre reproductible à verrou identique | Template qui écrase une modification | Temps évité et échecs supplémentaires | F4 |
| Réparation | Régression ciblée et contrôles préservés | Attente contradictoire du graphe | Coût de récupération | F5 |
| Concurrence | Intégration de deux branches compatibles | Lecture périmée d’un contrat | Gain de chemin critique net | F6 |
| Usage quotidien | Réservation après redémarrage | Double admission d’une table | Temps de test et occupation mémoire | F7 |
| Export | Lancement sur cible propre | Bibliothèque manquante | Taille et transfert du paquet | F8 |
| Multiprojet | Reprise après déconnexion | Fichier homonyme d'un projet voisin | Attente et saturation | F9 |
| Studio | Clavier, diff et sauvegarde conditionnelle | Modification simultanée | Délai de retour d'une action | F10 |
| Workflow | Même plan en CLI et en vue native | Quatre cartes superposées | Coût d’une révision | F11 |
| Multilangage | Compilation puis comportement réel | Profil absent | Coût d'une capacité ajoutée | F12 |
| Rentabilité | Cohorte complète rapprochée | Échecs oubliés ou serveur compté deux fois | Coût complet par application réussie | F13 |

## Pièces jointes

[Audit historique](../qa/AUDIT_ARCHITECTURE_NIMFACTORY_2027-01-01.md) · [Données de campagnes](reference/resultats.json) · [Contre-épreuve de plan](reference/contre-epreuve-graphe.json) · [Contre-épreuve de réparation](reference/contre-epreuve.json)

[Contrats Nim](annexes/contracts.nim) · [Schéma F0](annexes/command.schema.json) · [Commandes valides et invalides](annexes/commands.json) · [Admission SQL réduite](annexes/admission.sql) · [Témoin N01](annexes/n01.nim) · [Cas binaires](annexes/cli-cases.json) · [Contrôleur documentaire](annexes/verify.py)

**Statut.** Ce dossier est une spécification de construction. Ses exemples isolés permettent de vérifier les conventions et certains calculs. Les mesures de la révision 10a1b48 concernent l’ancien produit. La vitesse, le taux de réussite et la rentabilité du nouveau système restent à établir.
