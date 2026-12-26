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
