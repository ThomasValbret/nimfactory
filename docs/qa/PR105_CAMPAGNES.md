# PR 105 — Contrôle des preuves de fin de campagne

Le 26 décembre 2026, sur la [PR 105](https://github.com/ThomasValbret/nimfactory/pull/105).

## Reproduction des deux échecs

La [CI initiale](https://github.com/ThomasValbret/nimfactory/actions/runs/51853573974)
portait sur `a10419138e82513b764590f9a3b5cad40e5a7320`. La macro JSON de Nim
analysait `:$` comme un opérateur dans le diagnostic d'exception. La recette
Omnitest tentait de lire un champ sur une trace de type chaîne. Les deux
erreurs ont été reproduites localement.

## Contrôles sur le candidat local

Nim 2.4.2, Linux x86_64, dépendances de `SOURCE_REVISION`. Le binaire indique
`build_clean=true`. Empreintes avant ajout de ce reçu et publication GitHub,
qui changent l'identité Git intégrée au binaire.

| Objet | Empreinte |
| --- | --- |
| Commit de test local | `92969734a6783fbf1c0e34ae66d59935fba703bc` |
| Sources Nim, `git rev-parse HEAD:src` | `7c313f7060065cc8a7e3c5950da53e83beb8e0a1` |
| Recette, `git rev-parse HEAD:scripts/qa/omnitest_campaign.py` | `756def3b47065acdc23d11765d143fb518479b63` |
| SHA-256 du binaire local de test | `5a3a44d308f2f8c5d7534dfb851e428138289e563b1c3f3d94c4da8a7db50826` |

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
python3 -B tests/service/test_omnitest_recipe.py
nim check --hints:off --warnings:off -d:ssl src/nimfactory_cli.nim
mkdir -p build/lot4
nim c --parallelBuild:6 --hints:off --warnings:off --nimcache:build/nimcache-campaigns -o:build/lot4/pr105 src/nimfactory_cli.nim
build/lot4/pr105 campaign version
sha256sum build/lot4/pr105
python3 -B tests/service/test_campaign_cli.py "$PWD/build/lot4/pr105" CampaignCLI.test_budget_limit_mid_campaign_keeps_typed_failure_and_no_replay
```

Les 15 tests Python de la recette passent. Une trace absente ou mal formée
donne `trace_complete=null`. Les booléens explicites restent distincts. Les
témoins négatifs vérifient que les champs privés sont exclus et que les
preuves valides restent disponibles quand un champ voisin est illisible.

Le témoin CLI passe avec le vrai moteur et un serveur HTTP local simulé.
La préqualification consomme deux envois. Le troisième appartient à la mission
principale. Le plafond bloque le quatrième avant HTTP. L'exception de phase
`budget` reste visible, le cas reste `unknown`, et la reprise conserve le
registre et les trois requêtes. Aucune inférence distante. Ce témoin ne
permet pas d'attribuer rétroactivement une cause à l'arrêt de la fiche 7.
