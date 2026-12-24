# Lot 1a — correction du reçu de refus des plans après validation du broker

Date : 24 décembre 2026. Mandat : « CI rouge ». PR : [#90](https://github.com/ThomasValbret/nimfactory/pull/90).

## Défaut reproduit

Au HEAD `c097a247b3d901de7eac30736e3c850711cd0cdb`, la [CI 51571302909](https://github.com/ThomasValbret/nimfactory/actions/runs/51571302909) échoue dans `offline-profiles`, suite `plan_results`. Les dix autres jobs de contrôle ont réussi ; le job agrégateur échoue en conséquence.

Le broker refuse correctement une réponse JSON à clés dupliquées avec `structured_output_invalid`. Le retour anticipé de `projectAsk` omet toutefois `plan_result_admission`, attendu par `tests/qualification/test_plan_profile_results.nim:88–99` au SHA initial. Le même défaut a été reproduit pour `projectRevise` avec un témoin supplémentaire.

## Correctif et identité

- Source publiée : `61ddbf254916f6d40f5706d7a17a545765fd3eb1`.
- Source compilée localement : `9f455959e20621d15698bca08672fedcbc756cf5`.
- Arbre Git identique des deux sources : `11a331d83184034e062c9d7f6ffea9907298ec46`.
- `src/nimfactory/project/pipeline.nim:675–684,3645,4184` au SHA publié : attacher le reçu existant après un refus structuré d'un appel de profil admis et effectivement invoqué. Les erreurs HTTP et les autres échecs ne deviennent pas des verdicts de parsing.
- `tests/qualification/test_plan_profile_results.nim:34–97` : témoin du réviseur, non-publication, identité de tentative et empreinte de réponse, usages relus depuis le store, un seul appel par refus et deux erreurs HTTP 503 sans faux reçu de parsing.

Le diff applicatif ajoute 13 lignes ; le test ajoute 65 lignes. Aucune assertion historique n'est supprimée ou assouplie. La revue indépendante du code et des journaux rouges n'a trouvé aucun blocage. Aucun pin, vendor, mécanisme de récupération ou workflow CI n'est modifié.

## Preuves exécutées

| Contrôle | Résultat |
| --- | --- |
| Test historique sur le HEAD initial | Rouge : reçu `planner` manquant |
| Témoin supplémentaire sur le moteur initial | Rouge : reçu `reviser` manquant |
| Suite complète des résultats de plans après correction | Verte, parcours historiques et nouveaux témoins |
| `python3 scripts/qualify_agent_profiles.py` | Verte : 4 suites, 8 profils observés, 26 entrées de catalogue |
| Vérification indépendante du verrou | Verte : 9 contre-épreuves, 8 profils |
| Vérification depuis le répertoire du module | Verrou identique, comparaison réussie |
| Test Nim compilé avec verrou strict | `PROFILE_LOCK_STRICT_OK profiles=8` |

Les journaux, les empreintes des sources et des binaires et le rapport brut sont conservés dans [le reçu machine](../qa/ci90_2026-12-24/receipt.json). Le rapport brut de qualification garde le SHA local réellement exécuté ; la correspondance avec le SHA publié repose sur l'égalité de l'arbre Git.

Reproduction sur un checkout propre du SHA source, avec Nim 2.4.2 et les vendors de `SOURCE_REVISION` :

```bash
NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1 python3 scripts/qualify_agent_profiles.py
python3 scripts/verify_profile_lock.py --self-test
nim c -r --hints:off --warnings:off --path:src \
  --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  -d:nimfactoryProfileEvidence=build/agent-profile-qualification \
  -o:build/test_profile_lock_v1 tests/qualification/test_profile_lock_v1.nim
```

## Portée

Les nouveaux cas HTTP 503 sont des réponses d'erreur complètes, pas des pertes de transport d'issue inconnue. Le témoin de comptabilité conserve les compteurs et un prix inconnu ; il n'est pas présenté comme une nouvelle preuve de règlement d'un prix connu. La CI complète du nouveau HEAD reste à lire dans les checks de la PR.

Aucun appel de modèle distant, aucune dépense : **0 EUR**. Le lot 1b n'est pas lancé.
