# Omnitest — fiche 21 : qualification intégrée des lots 21a à 21d

## Autorisation

Utiliser le SHA exact du champ `version` de `omnicard-21.json` sur la
branche `omnicards`. La recette doit construire et préparer ce candidat
propre, sans clé ni inférence lors de la préparation, puis obtenir
l'approbation explicite du plan. Ne lancer qu'après fusion et CI verte
du lot de qualification 21e et vérification de l'arbre de main.
La fiche n'autorise pas une dépense à elle seule.

La PR #127 (21d) a passé les 13/13 jobs de la [CI 53046508198](https://github.com/ThomasValbret/nimfactory/actions/runs/53046508198)
au SHA `d27f34f1009e167dae4e8d809567d008202c4413`. Le lot 21e ne modifie aucun fichier du moteur,
du SDK, des oracles ou des packs historiques. Il ajoute un témoin
d'intégration du manifeste et de la récupération suivie des contrôles
de livraison, et le présent protocole.

## Corpus, quotas et politiques

Même corpus de 96 cas que C20 : 8 cibles déclarées (GPT-OSS 120B et MiMo
v2.6 Pro, quatre répétitions par modèle), 12 scénarios, 32 gates, 64
missions principales (48 ordinaires, 16 à défaut imposé). Les 72
parcours ordinaires autorisent la réparation bornée du vérificateur.
Les 24 parcours à défaut imposé conservent leur mécanisme propre.
Les 96 cas activent le contrôle préalable et le contrôle transactionnel.
Tous les paramètres historiques sont conservés, avec seulement
`pre-delivery-oracle=yes` et `transactional-delivery-oracle=yes` en plus.
Les paramètres exacts sont dans
`tests/fixtures/campaigns/omnitest-21/parameters.json`.

Budget global 5 USD maximum, 720 envois maximum, mêmes 12 enveloppes
de série, parallélisme 1. Les réservations inconnues restent comptées.
Aucune recharge, aucun nouveau modèle en cours de mission, aucun rejeu
des tentatives incertaines. Les contrôles indépendants sont locaux ;
ils ajoutent de la durée, pas d'inférence.

## Préqualification hors ligne

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_campaign_21_cli.py build/campaign-tests/nimfactory
```

Le nouveau témoin doit préparer le manifeste intégral des 96 positions
avec un catalogue synthétique et zéro envoi, vérifier les quotas,
l'ordonnancement, les gates, les identités de transport, et les politiques
du manifeste et de la projection. Le second témoin exerce une réparation
de module importé (source transitive du vérificateur) suivie des trois
contrôles : réussite complète ou refus transactionnel compensé, dans les
modes json_patch et tooled. Les anciens témoins d'isolation, de codec,
d'incertitude et de compensation demeurent obligatoires.
Ne pas interpréter une CI hors ligne verte comme une qualification live.

## Analyse attendue

Référence C20 : 64/96 qualifiés, 30/32 gates, 34/64 missions, 19/48
autonomes, 15/16 récupérations imposées, 22 échecs, 3 inconnus,
7 bloqués, 67 livraisons moteur dont trois refusées par l'oracle,
neuf refus initiaux de plan, deux refus préclaim du vérificateur.
Coût estimé réglé 0,904551 USD, trois réservations 0,022119 USD.
Comparer les positions conclusives communes et les 96 positions
complètes ; ne pas retirer les bloqués du dénominateur.

- Mesurer la qualification finale et l'autonomie réelle, par scénario,
  mode et modèle. Séparer refus d'admission, défaut de construction,
  récupération effective et livraison.
- Sur les 72 autorisations, compter les motifs
  `verifier_repair_admission` (refus avant claim), les interventions
  `repair:deterministic`, leur verdict, scope_kind/target_count,
  le coût et la qualification finale. Une autorisation n'est pas une
  réparation ; une réparation réussie n'est pas une livraison.
- Sur les revues du brief, compter les reprises de codec
  `brief_transport_stage/status`, les refus persistants et le coût.
  Ne pas assimiler un mapping accepté à une preuve d'exécution.
- Distinguer préflight refusé (aucune livraison), oracle transactionnel
  refusé et compensation attestée, livraison incertaine (arrêt global),
  et oracle final refusé après commit. Comparer les défauts de
  comportement totaux, pas seulement la baisse des fausses livraisons.
  Les trois contrôles ne corrigent pas le programme par eux-mêmes.
- Vérifier l'intégrité de la destination, le registre racine/séries,
  les réservations et l'absence de rejeu. Les estimations ne sont pas
  des factures. L'isolation logique ne garantit pas l'indépendance
  physique des fournisseurs.

Objectifs : dépasser 64/96 et 19/48, maintenir la récupération imposée,
réduire les refus initiaux et les cas bloqués, zéro livraison déclarée
alors qu'un oracle préalable ou transactionnel l'a refusée. Aucun de
ces objectifs n'est un résultat acquis. Les politiques simultanées et
les variations stochastiques limitent l'attribution causale.

## Preuves privées à conserver

Conserver la recette originale (plan approuvé, binaire figé, native,
artefacts et observations), sans déplacer son répertoire. Publier la
synthèse expurgée et ses empreintes comme d'habitude. **Ne pas publier
automatiquement les dossiers bruts**. Sélectionner les cas exécutés
ayant un refus de réparation, de préflight, de transaction, une
incertitude de livraison ou un oracle final refusé. Si la sélection
est vide, ne pas inventer de dossiers. Avec autorisation humaine,
exporter les numéros 1-based de la synthèse, par petits lots, depuis
la recette originale :

```bash
umask 077
python3 -B scripts/qa/campaign_case_bundle.py export \
  --recipe-output "$RECIPE_OUTPUT" \
  --out "$PRIVATE_PARENT/nimfactory-c21-cas-selectionnes" \
  --authorize-plan "$APPROVED_PLAN_SHA256" \
  --jobs "$SELECTED_JOB_NUMBERS" --acknowledge-private-content \
  > "$PRIVATE_PARENT/nimfactory-c21-recu.json"
```

Conserver le reçu séparément et vérifier le manifeste suivant
`docs/CASE_BUNDLES.md`. Aucun rejeu, même pour les oracles ; si une
pièce manque, l'indiquer. Les cinq dossiers C20 (2,5,28,40,70) restent
à collecter séparément si leur recette originale existe encore. Pas
de diagnostic causal des trois faux positifs historiques sans eux.

Aucune dépense fournisseur ni fusion effectuée par ce lot.
