# Fiche 15 — Mesurer chaque scénario et diagnostiquer un envoi interrompu

## Bilan de la fiche 14 du 28 décembre 2026

Le [rapport Omnitest](https://github.com/ThomasValbret/Omnitest/blob/c1db2e93b440945251727c91f3c4d20a5b7ba4de/runs/run-20261228T050053-f04a158cd362b5b9/report.json) indique que l’exécution s’est arrêtée en échec après 223,238 s. Le [reçu natif](https://github.com/ThomasValbret/Omnitest/blob/c1db2e93b440945251727c91f3c4d20a5b7ba4de/runs/run-20261228T050053-f04a158cd362b5b9/evidence/attempt-20261228T050053-6c6de253121fd986/2/nimfactory-summary.json) termine en `unknown`. Son SHA-256 `ae4d51bd56c66ee3531183c79e91aeb9add7dac77834de38797e6bb72210038a` correspond au [manifeste de preuves](https://github.com/ThomasValbret/Omnitest/blob/c1db2e93b440945251727c91f3c4d20a5b7ba4de/runs/run-20261228T050053-f04a158cd362b5b9/evidence/manifest.json). La [fiche 14](https://github.com/ThomasValbret/nimfactory/blob/a324f85b45fb0f99a564631ac4268d93ca767811/omnicard-14.json) a testé `b4a4ae72c557a562c66ab9fdb4b71b64463430cd`. Ce commit et la fusion de la [PR 113](https://github.com/ThomasValbret/nimfactory/pull/113) sur `568539fb7367e1798f9b73129fa20718048a94b4` ont l’arbre `6462ab88713250ed7d2567a34cd841c87d3fd369`.

| Parcours | Qualifiés | Échecs | Inconnus | Non lancés |
| --- | ---: | ---: | ---: | ---: |
| Préqualification autonome | 7 | 1 | 0 | 0 |
| Préqualification de reprise | 8 | 0 | 0 | 0 |
| Agrégation | 1 | 0 | 0 | 7 |
| Extension d’un projet existant | 0 | 0 | 1 | 7 |
| Fusion d’intervalles | 0 | 0 | 0 | 8 |
| Reprise locale et révision structurelle | 0 | 0 | 0 | 16 |
| **Ensemble** | **16** | **1** | **1** | **38** |

Les 16 qualifications attestent la livraison et la réussite de l’oracle externe sur la destination. Le moteur a exécuté les 16 préqualifications avant toute mission principale. Il s’est arrêté avant de parcourir les trois missions dépendant de la préqualification refusée B2. Le journal les compte parmi les 38 cas non lancés. Aucun cas n’a encore reçu le statut `blocked`.

## Comparaison appariée

Rapprocher le [reçu de la fiche 13](https://github.com/ThomasValbret/Omnitest/blob/b82b01f69e633c3098495629d70d78110a766d2b/runs/run-20261227T211734-35d2ac87b4e9e627/evidence/attempt-20261227T211735-229f674db01238c4/2/nimfactory-summary.json) et celui de la fiche 14 par modèle, répétition et scénario. Les deux journaux suivent la même séquence de sept cas par cible. Retenir uniquement les paires avec un verdict `qualified` ou `failed` des deux côtés. Les 17 paires obtenues sont les 16 préqualifications et le cas 2 (agrégation, GPT-OSS, premier passage).

| Sur ces mêmes cas | Fiche 13 | Fiche 14 |
| --- | ---: | ---: |
| Préqualifications autonomes | 6/8 | 7/8 |
| Préqualifications de reprise | 8/8 | 8/8 |
| Agrégation A1 | 0/1 | 1/1 |
| Total qualifié | 14/17 | 16/17 |
| Échanges physiques attestés | 41 | 81 |
| Jetons en entrée | 69 515 | 183 354 |
| Jetons en sortie | 15 976 | 42 135 |
| Coût estimé en micro-USD | 31 125 | 84 736 |

Les 14 réussites précédentes se maintiennent. Les deux gains concernent les cas 2 et 8. Le premier livre l’agrégation en trois étapes et 19 échanges. Le second, une préqualification MiMo, réussit après une révision et 18 échanges. À lui seul, il représente 34 766 micro-USD. Sur les huit préqualifications de reprise, chaque correction locale utilise toujours un seul échange. Les traces et les deltas du registre concordent sur les 17 cas. Un seul résultat principal comparable ne permet de conclure ni à un gain général d’autonomie ni à la supériorité d’un modèle.

Deux refus initiaux `structured_output_invalid` de MiMo ont exercé la nouvelle récupération. Au cas 50, le plan corrigé a été publié puis la livraison qualifiée. Au cas 15, le JSON suivant est arrivé jusqu’au contrôle `check_catalog`, qui l’a refusé. La preuve publique ne fournit ni l’alias ni le sous-motif. Le traitement des références littérales est une hypothèse éprouvée sur des exemples synthétiques.

## L’interruption du cas 3

GPT-OSS A1 avait publié son plan et terminé une étape. La deuxième a été interrompue. La dixième invocation est classée `provider_error`, avec `provider_cost_unknown` et une trace `exchange_incomplete`. L’effet du candidat reste indéterminé. La destination propriétaire est préservée, sans livraison ni exécution de l’oracle. Le cas 45 de la fiche 13 concernait aussi l’extension d’un projet avec GPT-OSS. La similarité des symptômes ne suffit pas à identifier une panne commune.

Le cas 3 ajoute neuf envois soldés pour 6 017 micro-USD. Le registre totalise donc 90 envois soldés et 90 753 micro-USD estimés. Un envoi reste réservé pour 7 373 micro-USD. Aucun montant final n’est attribué à cette invocation. Conserver cette campagne intacte, sans réémission ni libération de la réservation.

## Ce que change le lot

1. **Diagnostic de transport.** Le moteur rapproche la première invocation indéterminée de sa capture physique, de l’intention et du reçu de fin. Il distingue une coupure, un statut HTTP hors 2xx, un corps vide et une erreur de traitement après réponse HTTP. La projection publique filtre les catégories et les valeurs numériques. Le diagnostic reste indépendant du verdict et du registre.
2. **Catalogue.** Pour un plan compact admis par le profil et doté de compteurs connus, la politique de réparation autorise une correction locale sans génération de plan supplémentaire. Le moteur retire un préfixe de référence placé sur une clé quand la correspondance est unique, ou relie les copies littérales exactement identiques à leur définition. Le compilateur refuse toujours les définitions orphelines, les collisions, les références inconnues et les commandes invalides. La revue indépendante reste obligatoire. La synthèse expose le sous-motif et les compteurs de correction.
3. **Ordre d’exécution.** L’option `scenario_rounds` fixe une permutation exhaustive des missions principales. L’ordre est scellé dans l’empreinte du manifeste. La préparation et la reprise vérifient chaque position du journal avant le premier envoi. Les anciennes fiches gardent leur ordre historique. La première issue inconnue arrête toujours la campagne.

### Lire les preuves privées de la fiche 14

Depuis le serveur d’origine, avec le nouveau binaire, cette commande lit uniquement le journal existant. Le chemin ci-dessous correspond à la première préparation standard du projet enregistré sous `nimfactory`. Si plusieurs préparations existent, utiliser le champ `output` du reçu Omnitest de la fiche 14 suivi de `/native`.

```bash
ROOT="${OMNITEST_HOME:-$HOME/.local/state/omnitest}/plans/nimfactory/14/output/native"
build/nimfactory15 campaign diagnose --out "$ROOT"
```

Le résultat ne contient aucun corps de requête ou de réponse. Une trace absente ou modifiée empêche l’attribution. Les captures privées du serveur n’étaient pas jointes au rapport public. La cause HTTP du cas 3 réel reste ouverte.

## Protocole de la fiche 15

Les mêmes 56 cas, les deux modèles, l’ordre des cibles A1 B1 B2 A2 B3 A3 A4 B4, les trois corpus, les oracles, le plafond commun de 5 USD, la limite de 448 envois et la largeur d’une inférence restent inchangés. L’ordre des missions principales change pour limiter les données manquantes si l’extension interrompt encore une exécution.

| Rang prévu | Mission | Règle |
| --- | --- | --- |
| 1 à 16 | Préqualifications | Deux portes indépendantes par cible |
| 17 à 24 | Agrégation | Huit cibles, sous réserve d’admission |
| 25 à 32 | Fusion d’intervalles | Même ordre des cibles |
| 33 à 40 | Correction locale | Préqualification de reprise |
| 41 à 48 | Révision structurelle | Préqualification de reprise |
| 49 à 56 | Extension d’un projet existant | Préqualification autonome |

Utiliser `job` pour identifier les lignes historiques et `schedule_position` pour l’ordre prévu. Les positions incluent les cas bloqués et non lancés. L’ordre peut modifier les conditions de service du fournisseur. Comparer les résultats et les coûts par mission, puis les transitions individuelles. Isoler les cas avec correction locale du catalogue, les plans effectivement publiés, les livraisons refusées par l’oracle et les invocations non soldées.

## Reproduction hors ligne

Révision de code `64077a07094cb3beb16d67161bea2242526aa892`, arbre `e8894f764fe194095ed138e7a890ae465b494e9f`. Le binaire de cette révision sous Linux x86-64, Nim 2.4.2, a pour SHA-256 `2b4905ed608459450131c4b35b219b40a7a48b3ffbb076213eac606874c5374e`. Le commit documentaire qui suit sert de référence à la fiche. L’empreinte du binaire dépend du commit et de l’environnement de compilation.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
git show origin/omnicards:omnicard-15.json > build/omnicard-15.json
bash scripts/fetch_sdk.sh
bash scripts/test_wave_a.sh
bash scripts/test_campaigns.sh
for source in tests/project/test_witnesses_t1_t2_t3.nim tests/project/test_objective_pipeline.nim tests/qualification/test_plan_profile_results.nim tests/project/test_truncation_noop_recovery.nim
do
  nim c -r --hints:off --warnings:off -o:build/"$(basename "$source" .nim)" "$source"
done
nim c -d:release -d:ssl --hints:off --warnings:off -o:build/nimfactory15 src/nimfactory_cli.nim
python3 -B tests/service/test_campaign_cli.py build/nimfactory15
python3 -B tests/service/replay_omnitest_11.py build/nimfactory15 build/omnicard-15.json
```

Les essais sur serveur local simulent les coupures, les statuts 429 et 503, une réponse 204 et une erreur retournée sous HTTP 200. Trois journaux de panne synthétiques produits par le binaire de la fiche 14 ont été relus sans nouvel envoi ni changement du contenu de la base. Les tests de permutation couvrent l’omission, le doublon, l’introduction d’une préqualification et l’altération d’une ligne ultérieure. Le rejeu complet vérifie 56 qualifications, 16 corrections locales, 8 révisions et 208 échanges synthétiques, sans envoi supplémentaire au deuxième passage. Il ne prédit pas les résultats réels.
