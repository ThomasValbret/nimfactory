# Audit comparatif NimFactory · 1er janvier 2027

Sur GitHub, ouvrir d'abord la [synthèse exécutive en PDF](SYNTHESE.pdf) ou lire [l'analyse des résultats](reports/03_RESULTATS_E2E.md). Pour le lecteur interactif, télécharger cette branche puis ouvrir [AUDIT.html](AUDIT.html) dans un navigateur pour les 14 chapitres, les trois annexes et les captures. La [synthèse](reports/00_SYNTHESE_EXECUTIVE.md) ([PDF](SYNTHESE.pdf)), les [18 réponses](reports/13_DECISION_RECOMMANDEE.md) et les [lots de développement](reports/12_FEUILLE_DE_ROUTE.md) sont également disponibles en Markdown.

Le travail porte sur [main 10a1b48c9404950ad531e198e226d9785a709b24](https://github.com/ThomasValbret/nimfactory/tree/10a1b48c9404950ad531e198e226d9785a709b24) et [nimfactory2 c61d726e381c71d4dfe236f7a147155abde94ab5](https://github.com/ThomasValbret/nimfactory/tree/c61d726e381c71d4dfe236f7a147155abde94ab5). NF2 désigne nimfactory2. Aucun ancêtre commun identifié par Git. Les tableaux et journaux sans colonne de version héritent de [manifest.json](manifest.json), y compris dans les références relatives aux modules.

## Où trouver les preuves

| Question | Fichiers |
|---|---|
| Comment refaire ou contrôler l'expérience ? | [Protocole](REPRODUCTION.md), [journal](PROGRESSION.md), [scénarios](campaign/scenarios/index.json), [empreintes](SHA256SUMS) |
| Quels chemins sont raccordés ? | [Architecture](reports/01_ARCHITECTURES.md), [modules](results/architecture_modules.csv), [lots NF2](results/architecture_lots.csv), [fonctions](results/features.csv), [écarts](results/gaps.csv) |
| Qu'est-ce qui fonctionne ? | [Comparaisons](results/comparison.csv), [par objectif](results/per_scenario.csv), [par catégorie](results/categories.csv), [paires](results/pairs.csv), [agrégats](results/summary.json) |
| Quel coût et quelle incertitude ? | [Coûts](results/costs.csv), [réservations](results/reservations.json), [environnement](results/environment.json), [rapport](reports/06_COUTS_ET_PERFORMANCES.md) |
| Pourquoi un échec ? | [Symptômes](results/failures.json), [causalité](reports/09_ANALYSE_CAUSALE.md), [reprise](results/interruptions.csv), [preuves d'interface](reports/07_STUDIO_ET_WORKFLOWS.md) |
| Quel avenir ? | [Briques à conserver](reports/10_COMPOSANTS_A_CONSERVER.md), [architecture cible](reports/11_ARCHITECTURE_CIBLE.md), [lots](reports/12_FEUILLE_DE_ROUTE.md) |

**Niveaux de preuve** · OBSERVÉ signifie essai effectué, y compris un défaut. VÉRIFIÉ DANS LE CODE vient de la lecture des sources. HISTORIQUE est réservé à un rapport antérieur. DOCUMENTÉ identifie une annonce ou un prérequis. INFÉRÉ et PROPOSÉ distinguent l'interprétation et la décision. ABSENT se limite à la surface examinée. NON TESTÉ ne reçoit aucun crédit. BLOQUÉ indique un obstacle identifié. La légende s'applique à tous les chapitres. Les données de campagnes antérieures n'entrent pas dans les dénominateurs.

Les résultats live comprennent des réponses et du code généré sur des données synthétiques, à traiter comme non fiables. Aucune clé, base privée de projet, installation SDK ou binaire produit n'est nécessaire pour lire le dossier. Les exemples d'environnement ou de marqueurs de test ne constituent pas des identifiants. Le dossier est figé. Vérifier sans appel payant par `python3 campaign/runner.py verify`.

## Copie de publication

Les résultats, les preuves et les rapports sont identiques au dossier scellé le 1er janvier 2027. Le chemin privé du fichier d'identifiants a été retiré des scripts de pilotage. La variable de configuration de remplacement est décrite dans [le protocole](REPRODUCTION.md). Le manifeste indique les fichiers adaptés et l'empreinte de la liste de contrôle initiale. Les empreintes de cette copie sont dans [SHA256SUMS](SHA256SUMS).
