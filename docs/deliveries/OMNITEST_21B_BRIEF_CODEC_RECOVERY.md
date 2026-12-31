# Lot 21b — récupération bornée du codec de revue du brief

## Base et observation

La PR #124, lot 21a, est qualifiée hors ligne au SHA `d7cca2a22cfeda0f3082209bd706a27e173c379b` :
[CI 52912462412](https://github.com/ThomasValbret/nimfactory/actions/runs/52912462412),
13/13 jobs verts. Les témoins de cône et les 13 méthodes du banc de
récupération réussissent. #124 est sortie du brouillon, sans fusion
effectuée par ce lot.

C20 a enregistré 9 refus initiaux de plan contre 4 dans C19 ; plusieurs
refus terminaux relèvent de la revue du brief. Les preuves publiques ne
permettent pas de connaître la cause exacte de chacun. Inspection du
moteur : `extractBriefWithLedger` retourne immédiatement après une
réponse rejetée par le codec du profil ; `reviewBriefWithLedger` aussi.
La reprise historique de mapping ne concerne que des réponses déjà
acceptées par ce codec, mais invalides dans leur forme de mapping.
Le planificateur initial possède en revanche une garde de reprise du
codec avec attestation de normalisation et comptabilité.

Ce lot corrige cette asymétrie reproductible. Il ne prétend pas résoudre
les refus de couverture réels, ni les trois livraisons refusées par
l'oracle dans C20. Leurs dossiers privés restent nécessaires.

## Contrat et budget

Réutiliser la garde du planificateur initial (`settledCodecRefusal`) :
profil exact admis, invocation et identifiant d'essai, réponse
`structured_output_invalid` de statut refused, coût connu,
compteurs fournisseur concordants et empreinte de normalisation du
corps rejeté. Aucune reprise d'une troncature ou d'une issue inconnue.

Activation : politique existante `NIMFACTORY_PLAN_FORMAT_REPAIR=1`,
route API, mode compact, bail vivant. En campagne le booléen scellé
`plan_format_repair` reste la source de cette politique. **Une invocation
supplémentaire au maximum par ask/revise**, partagée entre extraction
et mapping, même si les deux échouent successivement. Aucune deuxième
réparation de forme du mapping après une reprise de codec de ce mapping.
Les mécanismes historiques de reprise sémantique et leurs limites
restent distincts ; après une reprise de lacune, le mapping ne peut
pas bénéficier d'une nouvelle reprise de codec. Aucun plafond élargi.

Le modèle repart du même brief hôte (inventaire), ou de la même entrée
de revue (mapping) ; le corps rejeté n'est jamais réinjecté. Même rôle,
profil, broker, ledger, garde de bail et comptabilisation d'usage.
La réponse suivante doit être acceptée et comptabilisée pour être
validée ; citations exactes, domaines fermés, identité du brief,
admission des contrôles et vérification de couverture restent
obligatoires. Aucune exigence ou couverture n'est créée par défaut.

Le reçu privé `transport_repair` contient la réponse initiale et le
reçu de reprise. La projection publique conserve les codes fermés
`brief_transport_stage`, `brief_transport_status` et
`brief_provider_code`. Le statut validated atteste seulement la
validation du stade inventaire/mapping, pas une livraison ni une
preuve d'exécution. Une reprise d'inventaire validée n'autorise pas
un mapping rejeté. Aucun contenu brut n'est publié par la projection.

## Qualification prévue

- Nouveau témoin CLI sur moteur compilé avec serveur HTTP loopback :
  inventaire et mapping réparés ; échecs répétés ; quota partagé ;
  reprise non comptabilisée ou première réponse non comptabilisée ;
  inventaire non ancré dans le brief ; mapping mal formé ;
  lacune de couverture conservée ; rejeu sans envoi.
- Témoin Python de projection fermée des diagnostics.
- Tous les tests historiques de reprise du plan, admission du brief,
  couverture, commandes, récupération, budgets et livraison conservés.

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

Pas de compilation Nim locale revendiquée. Qualification requise par
la CI du candidat. Le lot part de la branche qualifiée de #124 :
#124 doit être fusionnée avant #125, et l'arbre de main et la CI du
nouveau candidat vérifiés. Aucun appel fournisseur réel ni fusion.
Pas de nouvelle fiche payante ni modification des oracles, SDK ou pins.

## Correctif du banc CLI — CI 52925275318

La [CI initiale](https://github.com/ThomasValbret/nimfactory/actions/runs/52925275318)
sur `8d371edd6714db498d746956d91904d62e68afbf` a validé onze jobs indépendants. Le job
offline-campaigns échoue dans les neuf sous-cas négatifs du nouveau
témoin CLI : `KeyError: 'owner_work_preserved'`, tous à la même
assertion finale. Les deux sous-cas positifs et les assertions
précédentes de statut, d'oracle, d'envois, de réservations, de trace,
de motif et de non-réinjection du corps rejeté passent. Le contrôle
agrégé échoue par conséquence. Aucun échec du moteur n'est établi
par cette exception du banc.

La fixture utilisait implicitement build_and_verify ; le reçu
owner_work_preserved est propre aux scénarios verify_delivery.
Le correctif active explicitement verify_delivery, avec un fichier
propriétaire notes.txt dans le seed. Les onze sous-cas et toutes les
assertions de comptabilité et d'admission sont conservés. Le test
exige désormais aussi la conservation des octets du fichier témoin
pour chaque sous-cas, la livraison et l'oracle sur destination pour
les réussites, et la conservation de l'état Git initial et l'absence
de hello.py dans la destination pour les refus. Le rejeu reste
contrôlé à dépense identique.

Aucun changement du moteur, des plafonds, des oracles, du SDK, de la
politique de reprise ou de la matrice CI. La nouvelle CI doit
qualifier le candidat corrigé et les suites qui suivent le banc.
