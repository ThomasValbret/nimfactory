# Campagne 20 — analyse des preuves publiques et décision du lot 21a

## Identité et limites des sources

- [Rapport Omnitest](https://github.com/ThomasValbret/Omnitest/blob/bb899e66d12c33a3075b35c29b66b9689ff431c5/runs/run-20261231T045326-5fdb5822fbcd7bae/report.json) : carte 20, candidat `ef9ad9e560fdf16bb49d8fbe5689e3cc23e05f14`, Omnitest 0.7.2, 04:53:27–05:30:28 UTC le 31 décembre 2026 ; échec du runner avec motif interrupted, code 1, signal 0. Ce motif ne prouve pas une interruption humaine.
- [Synthèse](https://github.com/ThomasValbret/Omnitest/blob/bb899e66d12c33a3075b35c29b66b9689ff431c5/runs/run-20261231T045326-5fdb5822fbcd7bae/evidence/attempt-20261231T045327-70e7bf5f9ce8980d/2/nimfactory-summary.json), blob `ab2bbaea3c016e01d1e963eae1e036408b40de29`, 207993 octets selon le manifeste de collecte, SHA-256 déclaré `4774624fe482d3399a19ca7362ee1152f6e0c5851cc331e37e51afd864ebe064`. Binaire `8657785814680ee9ff13e3c19190eecac69ce45a6ea80d6a5d1dfcf729e20b66`, identité native `e95b1fbffd94d8cb8748549f2955868273021f0d760b27e1c3c16f5e052de206`. Plan approuvé `cfa857f4036baf3cf773cb5e4fbebf7f10aaee4598e7ae4b65a727c0cb91649f`.
- Comparaison : [synthèse C19](https://github.com/ThomasValbret/Omnitest/blob/dabe6d42dc62b2a84fdbacb180c5af75a29ef78a/runs/run-20261229T032855-76afec51642cb5e9/evidence/attempt-20261229T032855-ef7e686beca81860/2/nimfactory-summary.json).
- Le manifeste public C20 ne contient que la synthèse, pas les candidats, plans, mandats, reçus complets ou observations brutes. Aucun diagnostic causal de ces pièces manquantes ne peut être revendiqué.

## Comparaison

| Indicateur | C19 | C20 |
| --- | ---: | ---: |
| Qualifiés / 96 | 64 | 64 |
| Échecs | 11 | 22 |
| Inconnus | 3 | 3 |
| Bloqués | 18 | 7 |
| Préqualifications / 32 | 32 | 30 |
| Missions principales / 64 | 32 | 34 |
| Missions autonomes / 48 | 17 | 19 |
| Défauts imposés main / 16 | 15 | 15 |
| Refus initiaux de plan | 4 | 9 |
| Livraisons moteur | 66 | 67 |
| Refus de l'oracle après livraison | 2 | 3 |
| Envois réglés | 436 | 567 |
| Envois réservés | 3 | 3 |
| Coût réglé estimé, micro-USD | 679564 | 904551 |
| Coût réservé, micro-USD | 22119 | 22119 |

Sur 74 positions conclusives communes : 63 qualifiées C19 contre 60 C20 (5 améliorations, 8 régressions). Cette comparaison et la qualification globale ne démontrent pas un gain causal des deux politiques activées simultanément. Les 89 cas exécutés attestent la préservation du travail propriétaire ; sept non exécutés n'attestent rien. Le plafond de série peut être atteint malgré une marge racine. Les montants ne sont pas une facture.

| Série | C19 Q/8 | C20 Q/8 | C20 Q/F/U/B |
| --- | ---: | ---: | --- |
| gate | 8 | 8 | 8/0/0/0 |
| aggregate | 5 | 5 | 5/3/0/0 |
| modify | 5 | 6 | 6/2/0/0 |
| merge-intervals | 0 | 1 | 1/4/1/2 |
| dependency-schedule | 1 | 1 | 1/6/1/0 |
| recovery-double | 8 | 8 | 8/0/0/0 |
| recovery-median | 7 | 8 | 8/0/0/0 |
| recovery-aggregation | 8 | 7 | 7/1/0/0 |
| gate-patch | 8 | 7 | 7/1/0/0 |
| merge-intervals-patch | 6 | 4 | 4/3/0/1 |
| gate-adaptive | 8 | 7 | 7/1/0/0 |
| merge-intervals-adaptive | 0 | 2 | 2/1/1/4 |

## Mécanismes observés

Les trois HTTP 500 (jobs 12, 64, 77, tous GPT-OSS) ont des reçus `series_stop_scope=effective_target`. Trois répétitions A restent bloquées dans la série adaptive (48,72,84). Deux cas sont bloqués par plafond commun de la série intervals (76,88), deux par préqualification (22,60). MiMo B1/B2 qualifient les intervalles adaptatifs après l'incident A1 ; B4 est exécuté mais échoue à l'admission. Il n'y a pas de preuve d'indépendance physique des infrastructures. Les trois réservations restent ouvertes ; aucun rejeu ne doit être tenté.

72 parcours ordinaires autorisent la réparation. Jobs 5 (graphe) et 40 (intervalles) : `deterministic_verify_failed` avec command_case/behavior_mismatch, puis `verifier_recovery_refused`, aucun reçu `repair:deterministic`. Le moteur historique exige un unique écrivain direct mono-fichier dont la cible est argv[1]. Les briefs sont multifichiers ; ce défaut de couverture est une hypothèse plausible, pas la cause certaine des deux refus. Aucun changement de route adaptive n'est attesté.

Les trois livraisons non qualifiées (jobs 2 agrégation, 28 intervalles tooled, 70 intervalles patch) ont un oracle exécuté et en échec, et un moteur delivered_local. Ne pas assouplir les oracles ou attribuer une cause non attestée. Les cas 17 et 89 du graphe montrent en outre les absences répétées de fichiers malgré deux révisions. Ne pas augmenter les plafonds ni ajouter une boucle sans motif.

## Collecte privée requise (aucun rejeu)

Le lot 20a permet d'exporter les dossiers originaux, sans exécuter un candidat ni un oracle. Chez le testeur, sur le répertoire **original** de la recette 20 contenant plan.json, frozen/nimfactory et native/ (pas le dossier GitHub public) :

```bash
umask 077
RECIPE_OUTPUT='/chemin/vers/la/recette/20/conservee'
PRIVATE_PARENT='/chemin/prive/existant'
python3 -B scripts/qa/campaign_case_bundle.py export \
  --recipe-output "$RECIPE_OUTPUT" \
  --out "$PRIVATE_PARENT/nimfactory-c20-cas-2-5-28-40-70" \
  --authorize-plan cfa857f4036baf3cf773cb5e4fbebf7f10aaee4598e7ae4b65a727c0cb91649f \
  --jobs 2,5,28,40,70 --acknowledge-private-content \
  > "$PRIVATE_PARENT/nimfactory-c20-cas-2-5-28-40-70-recu.json"
```

Vérifier ensuite le manifeste avec l'empreinte du reçu conservée séparément selon docs/CASE_BUNDLES.md. Les fichiers bruts peuvent contenir des informations sensibles ; ne pas publier automatiquement. Si la recette originale est perdue, déclarer la preuve absente. Pour C19, les jobs 7/46 restent utiles en complément.

## Décision de lot

Priorité fonctionnelle 21a : étendre la **sélection d'un seul fichier** à un cône Python borné de dépendances terminées, sources explicites et écrivain unique, et rendre chaque refus préclaim explicite. Ce lot ne prétend pas résoudre les trois livraisons fausses ni permettre une correction multifichier. Préserver les tests historiques, le plafond d'une tentative par projet, les réservations incertaines, l'oracle indépendant et le contrat du plan. Suite : diagnostiquer les fausses livraisons et les refus exacts sur les dossiers privés, avant un nouveau lot de révision générale.
