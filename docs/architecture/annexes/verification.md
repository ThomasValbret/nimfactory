# Vérification du dossier

[Sommaire](../README.md) · [Reçu documentaire](../../qa/ARCHITECTURE_NIMFACTORY_2_2027-01-01.md)

## Reproduction hors ligne

Depuis `docs/architecture`, utiliser Nim 2.4+, un compilateur C, Python 3, SQLite 3.37+ et la bibliothèque de validation JSON Schema `jsonschema`. Ce dernier outil appartient à la vérification documentaire. Il n'est pas une dépendance du moteur. Le script crée un espace temporaire et ne modifie pas les projets. Lancer sans optimisation Python pour conserver les assertions.

```bash
python3 annexes/verify.py
```

| Contrôle | Attente | Ce qu’il établit |
|---|---|---|
| `JSON_SCHEMA_OK` | 4 cas, deux valides et deux refusés | Discrimination de deux formes de commande et rejet d’une option en trop ou d’un prix de mauvais type |
| `SQLITE_OK` | Deux connexions, une réservation et un reçu | Une transaction du modèle réduit gagne la dernière unité et son rejeu reste idempotent |
| `REFERENCE_OK` | 48 positions, 7/28, 239/292 | Rapprochement des lignes historiques et des totaux utilisés dans le dossier |
| `FORMULAS_OK` | Exemples H01, H04, H11, coût et cohorte | Arithmétique des cas présentés, sans validation statistique des seuils |
| `CONTRACTS_OK` | Types Nim compilés et assertions satisfaites | Prédicat partiel de preuve et bornes de H12 |
| `N01_OK` | 5 entrées acceptées et 5 sorties mutées refusées | Discrimination d’un LF supplémentaire à l’octet près |
| `DOCS_OK` | Index, 23 chapitres, fiches, références et exemples JSON | Cohérence documentaire locale |

La vérification ne lance aucun agent en production. Le programme correct et sa mutation sont écrits à la main. Le test SQLite n’est pas une qualification du futur ordonnanceur. Les documents de la branche historique et la nouvelle architecture restent séparés.

## Lecture sur un poste sans accès aux dépôts

Le fichier HTML fourni avec l’archive intègre le texte, les diagrammes et les petites pièces téléchargeables. Les sources Git et les références externes nécessitent un accès aux dépôts concernés. L’archive contient l’audit d’origine dont les liens vers l’ancien code pointent vers le SHA audité. Dans la copie de travail, ces mêmes références utilisent le dossier voisin. Le Markdown consolidé reprend les chapitres, les fiches et les exemples. Pour exécuter les contrôles, utiliser l’arborescence extraite de l’archive.
