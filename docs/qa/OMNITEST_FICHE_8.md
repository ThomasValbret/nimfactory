# Fiche 8 — Refus de préparation du 26 décembre 2026

## Constat

Sur le [candidat initial](https://github.com/ThomasValbret/nimfactory/commit/254e52793e276db8d18e2e90d633a293bbe86ccc),
la machine Omnitest a compilé la bonne révision et reçu la liste des modèles.
Les champs transmis par l'opérateur indiquent `models_status=complete`,
`source_document_status=format_changed`, `invalid_official_price_page` et
`price_count=0`. L'admission a refusé la cible avec
`price_unknown:official_price_page_not_observed`. Aucun plan approuvable
n'a été produit.

Le [tableau tarifaire public](https://ollama.com/pricing) consulté le 26 décembre
contient quatre cellules dont le texte est un tiret demi-cadratin (U+2013).
Le lecteur ne reconnaissait que le tiret ASCII pour une cellule manquante.
Il rejetait donc la page entière dès la première de ces cellules. Le correctif
reconnaît les deux marqueurs uniquement lorsqu'ils occupent toute la cellule.
Une entrée ou une sortie manquante laisse le tarif inconnu. L'absence de prix
du cache ne permet aucune estimation de jetons mis en cache. Les valeurs
signées, les changements d'unité et les colonnes inattendues restent refusés.

## Vérification hors ligne

Le poste de test ne peut pas joindre directement Ollama depuis la CLI.
Le rejeu a utilisé les 30 entrées du [catalogue public](https://ollama.com/api/tags)
et un tableau reconstruit avec les en-têtes et les cellules visibles ce jour-là.
Le transport des métadonnées a été simulé. Le lecteur Nim, la préparation
native, la recette et le kit de scellement ont été exécutés. Le HTML brut de
la requête initiale du serveur n'était pas disponible.

| Mesure | Candidat initial | Correctif |
| --- | --- | --- |
| Tarifs avec correspondance exacte | 0 sur 30 | 24 sur 30 |
| Admission de `gpt-oss:120b` | Refusée | Acceptée |
| Code de préparation | 2 | 0 |
| Plan | Absent | 3 scénarios, 48 envois maximum |
| Appels d'inférence | 0 | 0 |

Le correctif passe aussi à 3 USD dans le témoin réduit. Le nouveau plafond
de 5 USD demandé par l'opérateur est vérifié à 5 000 000 micro-USD dans
le manifeste et le plan. Il reste soumis à approbation. Un tarif de sortie
absent ne devient jamais un tarif nul. Deux contre-épreuves, montant invalide
et tarif absent pour le modèle choisi, ont conservé le code 2 sans plan.

Avec Nim 2.4.2 sous Linux x86_64, le binaire local de test du commit
`90ede491bd71afe1ad007c2e370cb8620a1a7299` avait pour SHA-256
`40b04e680a8797af2cc52f9f3e1cbe8b50e7c8e75d11671d7c95cab570796a13`.
L'arbre Git `HEAD:src` est `9ced982bfb0489ac8cca725738df75184b74ffb2`.
L'identité compilée change à la publication. La CI utilise le commit publié
et des données de test synthétiques, sans dépendre de la page actuelle.

Pour rejouer les contrôles ciblés après installation des dépendances épinglées,
depuis la racine du dépôt, exécuter les commandes suivantes.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build/test8
nim c -r --hints:off --warnings:off --nimcache:build/cache-test8 -o:build/test8/catalog tests/service/test_provider_catalog.nim
python3 -B tests/service/test_omnitest_recipe.py
```

## Exécution du 26 décembre après correction du catalogue

Le [rapport de la fiche 8](https://github.com/ThomasValbret/Omnitest/blob/b9d3a380130b2083d7214bdc7886e13ea1a3b23a/runs/run-20261226T022409-b203eb71c5c7798f/report.json)
porte sur `a6e93fc7ad1658a391b36fbfb3077f0ffeae2558`. Son arbre est identique
à celui de la fusion de la PR #106. Les empreintes des deux synthèses
ont été vérifiées contre leurs manifestes Omnitest.

| Mission | [Fiche 7](https://github.com/ThomasValbret/Omnitest/blob/8ea37ba29bf13683a00f7c46c8ef30a0829871a5/runs/run-20261225T195526-2041438b0a1481b4/evidence/attempt-20261225T195526-4d280d817114ec04/2/nimfactory-summary.json) | [Fiche 8](https://github.com/ThomasValbret/Omnitest/blob/b9d3a380130b2083d7214bdc7886e13ea1a3b23a/runs/run-20261226T022409-b203eb71c5c7798f/evidence/attempt-20261226T022409-b5f42a8f1c5a1abd/2/nimfactory-summary.json) |
| --- | --- | --- |
| Préqualification | Livrée, 4 envois | Livrée, 4 envois |
| Agrégation multifichier | Échec, 15 envois | Échec, 10 envois |
| Extension du dépôt existant | Issue inconnue, 5 envois | Livrée, 12 envois |

La fiche 8 a parcouru les trois cas. Les traces sont complètes et le travail
du propriétaire est préservé dans les trois cas. Les 26 envois sur 48
représentent 56 515 jetons d'entrée et 16 070 de sortie. L'estimation de
0,018131 USD sur 5 USD ne constitue pas une facture. Il ne reste aucune
réservation en attente. L'échec global tient à l'absence de livraison de la
deuxième mission.

Sur cette mission, le plan initial a été accepté. Une étape a réussi, la
suivante a échoué à la vérification, puis le moteur a accepté une révision.
Le plan v2 s'arrête sur `apply_failed` avec une étape terminée, une interrompue
et une en attente. L'action persistée est `reconcile_candidate`. La synthèse
publique ne contient ni le motif détaillé du refus ni les identifiants
d'étape. La reproduction suivante établit un défaut du moteur compatible
avec ces observations. Elle ne permet pas à elle seule d'attribuer l'incident
réel à ce défaut.

## Reproduction et contrôle de la reprise

Le numéro de tentative du RunStore recommence à `att-1` pour chaque version
du plan. L'ancien nom du dossier privé dépendait seulement du projet, de
l'étape et de la tentative. Lorsqu'une révision conservait l'identifiant
d'étape, la nouvelle base Git se retrouvait face au dossier de l'ancienne.
La vérification d'appartenance du dossier bloquait correctement sa réutilisation.
La version du plan entre maintenant dans l'identité des nouveaux dossiers,
dans l'intention enregistrée avant effet et dans le reçu du candidat.

Le témoin utilise la CLI, SQLite, les outils natifs, Git et un oracle
extérieur. Seuls les tarifs et les réponses HTTP sur la boucle locale sont
simulés. La première étape produit un fichier conservé. La deuxième omet
un fichier obligatoire. La révision réutilise le même identifiant et la
troisième étape dépend de sa réussite.

| Observation sur le témoin | Avant | Après |
| --- | --- | --- |
| Étape révisée | `candidate_prepare_failed` avant envoi | Validée |
| Étapes terminées | 1 sur 3 | 3 sur 3 |
| Premier candidat rejeté | Conservé | Conservé sans modification |
| Destination Git | Non livrée | Livrée et validée par l'oracle |
| Rejeu du succès | Sans objet | Aucun envoi supplémentaire |

Un dossier étranger placé au chemin attendu du nouveau candidat reste
protégé. Dans cette contre-épreuve locale, la commande a conservé
`candidate_prepare_failed`, `reconcile`, `unresolved_effect`,
`indeterminate` et zéro envoi pour cette tentative. Les coûts et envois de
la campagne restent comptabilisés séparément. Les contrôles T1, T2 et T3
continuent de refuser les faux succès.

Sous Linux x86_64 avec Nim 2.4.2, le binaire de référence de la fiche 8
compilé localement avait pour SHA-256
`0427894e446a0d9d451d19e58eecac6078562168a68fb91fecba6171bb0007e9`.
Le binaire local de contrôle de la révision
`e587e4b3f2e8696483e4e35fc6a27be6b7f20e3c` avait pour SHA-256
`bf5c83ab0a41683737a332901d2c6ab36465a0358e3351dad27b30bf78afd58c`.
L'arbre Git `HEAD:src` correspondant est
`fdf829e5dd27f919303d4015e9e140fa45813d31`. La publication change l'identité
compilée. Aucun appel de modèle externe n'a été effectué pendant ces contrôles.

Pour rejouer les témoins depuis un dépôt propre avec les dépendances épinglées,
utiliser les commandes suivantes.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build/test107
nim c --hints:off --warnings:off -o:build/test107/nimfactory src/nimfactory_cli.nim
python3 -B tests/service/test_campaign_cli.py build/test107/nimfactory CampaignCLI.test_tooled_revision_preserves_rejected_candidate_and_reuses_step_id
python3 -B tests/service/test_omnitest_recipe.py
nim c -r --hints:off --warnings:off -o:build/test107/tooled tests/project/test_m10_lotb_tooled_coder.nim
nim c -r --hints:off --warnings:off -o:build/test107/witnesses tests/project/test_witnesses_t1_t2_t3.nim
```
