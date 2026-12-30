# Campagne 19 — restitution privée ciblée, sans relance

## Motif et identité historique

Le résumé public de la campagne 19 atteste deux livraisons refusées par l'oracle :
job 7 (réparation de médiane après révision) et job 46 (intervalles par patch).
Il ne contient ni les candidats ni les sorties détaillées de l'oracle. Le lot
20a fournit le collecteur ; il ne prétend pas avoir retrouvé ou corrigé leurs
causes fonctionnelles.

- Run : `run-20261229T032855-76afec51642cb5e9`.
- Source testée : `06d0564a1db7e6c5265ed86b8f8398844c3c878a`.
- Binaire SHA-256 : `2b864016eaf96bc6f54f234323186e0bb28c88b7e134a77b004d96cce6032c1a`.
- Plan approuvé SHA-256 : `0776b257a923ef42627cbfef1de50034277ded4bd852f9bf334b0693001b5a1d`.
- Empreinte native : `1546f4c0f37c8975f43f6b2352cdb161163c2131ac1f78df2814d1ee6aaf93fe`.

Sources : [rapport Omnitest](https://github.com/ThomasValbret/Omnitest/blob/dabe6d42dc62b2a84fdbacb180c5af75a29ef78a/runs/run-20261229T032855-76afec51642cb5e9/report.json),
[résumé natif](https://github.com/ThomasValbret/Omnitest/blob/dabe6d42dc62b2a84fdbacb180c5af75a29ef78a/runs/run-20261229T032855-76afec51642cb5e9/evidence/attempt-20261229T032855-ef7e686beca81860/2/nimfactory-summary.json),
[manifeste public](https://github.com/ThomasValbret/Omnitest/blob/dabe6d42dc62b2a84fdbacb180c5af75a29ef78a/runs/run-20261229T032855-76afec51642cb5e9/evidence/manifest.json).

## Procédure pour le détenteur des preuves

Après qualification CI du collecteur, utiliser un checkout contenant le lot20a
sans modifier le répertoire de la campagne ancienne. `RECIPE_OUTPUT` doit être
le répertoire de recette **existant sur le serveur testeur**, contenant
`plan.json`, `frozen/nimfactory` et `native/`. Le répertoire du rapport public
Omnitest n'est pas cette source privée.

```bash
umask 077
RECIPE_OUTPUT='/chemin/vers/la/recette/19/conservee'
PRIVATE_PARENT='/chemin/prive/existant'
python3 -B scripts/qa/campaign_case_bundle.py export \
  --recipe-output "$RECIPE_OUTPUT" \
  --out "$PRIVATE_PARENT/nimfactory-c19-cas-7-46" \
  --authorize-plan 0776b257a923ef42627cbfef1de50034277ded4bd852f9bf334b0693001b5a1d \
  --jobs 7,46 --acknowledge-private-content \
  > "$PRIVATE_PARENT/nimfactory-c19-cas-7-46-recu.json"
```

Ne pas ajouter de clé API, `--allow-paid` ni de commande `campaign run`.
Ne pas effacer de verrou pour forcer une campagne en cours. Si les données
anciennes ont disparu, l'outil doit refuser ou indiquer les pièces absentes ;
un nouvel essai ne remplace jamais leur preuve historique.

Conserver séparément le reçu et vérifier le dossier avec la commande `verify`
du [guide](../CASE_BUNDLES.md). Les captures de transport ne sont pas requises
pour ce premier examen ; leur copie demande `--include-provider-traces`.
Le dossier n'est pas expurgé : ne pas le pousser automatiquement dans un dépôt
public. Sa communication doit être revue et explicitement autorisée.

## Critère de sortie de cette tranche

Pour chacun des deux cas : rattachement au SHA et au plan approuvés ; candidat
et destination disponibles avec inventaires contrôlés ; obligations/contrôles
présents dans les artefacts exportés ; observation exacte de l'oracle ; pièces
manquantes signalées sans fabrication. Ensuite seulement, dériver une
contre-épreuve hors ligne discriminante, vérifier le rouge, corriger la cause
et vérifier le vert sans changer l'oracle historique.

La récupération bornée de `deterministic_verify_failed` et l'isolation des pannes
par cible restent deux lots séparés. Aucune fiche payante 20 n'est activée par
cette restitution. Une future campagne conserve le corpus et les oracles,
porte son propre SHA exact à CI verte, et requiert une nouvelle autorisation.
