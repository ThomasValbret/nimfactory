# Lot 20b1 — intégrité et preuves préalables à la récupération du vérificateur

Date : 30 décembre 2026. Base : `41e06d95d29a808f243af683ee2b8587eb6334d9`,
après fusion de #119. La CI de cette base (`52829614494`) est réussie.
Cette qualification ne vaut pas qualification du présent candidat.

## Décision de périmètre

Avant d'automatiser la récupération de `deterministic_verify_failed`, fermer
une ambiguïté constatée dans le code : un refus d'intégrité du vérificateur
pouvait n'exister que dans `ok=false` et dans le message global. Le classificateur
`checkRecoveryDirective`, fondé sur les reçus de contrôle, le voyait alors comme
`behavior_or_unknown` au lieu d'imposer un arrêt pour inspection.

Ce lot corrige ce routage et produit un reçu d'éligibilité documentaire. Il
**n'ajoute pas encore de révision automatique**, de tentative de réparation,
de nouvel ordonnanceur ni de budget. La récupération active sera un lot séparé,
avec plafond durable, contrôle d'identité sous bail, absence de rejeu,
préservation des obligations et contre-épreuves de consommation.

## Correction native

`verifyDeterministicStep` conserve tous les reçus originaux et ajoute un refus
hôte `deterministic_verify_integrity`, de schéma CheckResult existant, lorsqu'un
garde-fou échoue : définition invalide, source absente ou périmée, recouvrement
source/copie dans les deux sens, identité de copie, mutation, identité d'arbre,
reçu étranger, observation manquante, couverture insuffisante ou exception.

Ce refus a `status=failed`, `outcome=fail`, `exit_code=-1` et aucune observation
fabriquée. Il ne prétend pas qu'un test comportemental a été exécuté. Le préfixe
hôte `integrity:deterministic_verify:` active le mécanisme **existant** :
`category=integrity`, `hold=true`, `recheck_allowed=false`,
`automatic_model_retry=false`. Le pipeline persiste ce blocage et demande
l'inspection ; aucun contournement du vérificateur ou de l'oracle n'est ajouté.
Les reçus invalidés par `verifyStepCriteria` restent dans
`details.invalidated_check_results` à titre de diagnostic ; ils ne sont jamais
réintroduits dans les preuves actives. Les observations brutes restent conservées.

## Projection `nimfactory.deterministic-recovery/0.1`

La projection se trouve dans `verify.details.deterministic_recovery`, donc
également dans le `verify.json` natif, les événements et les résultats d'étape
qui conservent déjà cette vérification. Pas de base parallèle ni de recalcul
public du verdict.

`revision_candidate=true` signifie seulement que les **préconditions de preuve**
ci-dessous sont satisfaites :

- arbre accepté identifié et inchangé, version de plan positive ;
- vérificateur explicite, sans agent affecté, profil ni périmètre d'écriture ;
- un reçu par critère, sans doublon ni contrôle étranger ;
- schéma attendu, exécution effective, même arbre et observation non vide pour
  chaque reçu ;
- au moins un échec, et uniquement des échecs comportementaux `command_case`
  exécutés, sans blocage de configuration, délai ou intégrité.

L'empreinte couvre l'identité projet/plan/étape/arbre, les critères et les reçus
complets, diagnostics compris. La projection n'expose pas ces diagnostics,
arguments, sorties ou chemins sources : elle conserve les empreintes, compteurs
et catégories fermées. Le `step_id` et la version restent visibles comme dans
les autres reçus natifs. Le reçu natif d'origine reste privé et peut contenir
des informations sensibles ; cette projection n'est pas un export expurgé de
l'ensemble du projet.

**Ce booléen n'autorise aucune action.** Il ne vérifie pas le budget disponible,
les permissions, le bail courant, l'absence de tentative fournisseur inconnue
ni la fraîcheur ultérieure des fichiers. Aucun consommateur ne doit en déduire
une relance ou une qualification. `automatic_model_retry` et
`qualification_claim` restent toujours faux. Aucun gain d'autonomie ou de tokens
n'est revendiqué.

## Vecteurs d'acceptation

Nouveau banc Nim `test_verifier_recovery_evidence.nim` : 11 tests, avec plusieurs
contre-épreuves par test. Il couvre un vrai programme Python correct puis
incorrect, la source périmée avant exécution, les recouvrements, la source
absente, le périmètre d'écriture interdit, les liens, les mutations de source
et de copie, les reçus étrangers ou sans observation, les collections de reçus
incomplètes/dupliquées, les statuts non exécutés et les empreintes liées aux
preuves. Les contrôles réels utilisent le CheckRunner et l'ArtifactStore
existants ; les altérations sont injectées après retour du runner.

Le banc CLI existant conserve ses assertions et vérifie en plus, en `json_patch`
et en `tooled`, le reçu réellement persisté après le mauvais comportement,
l'échec et la non-livraison conservés, le nombre exact de requêtes loopback,
le plan inchangé et les octets du reçu/candidat inchangés au rejeu.
Les six parcours positifs historiques sont conservés.

Le nouveau banc Nim est ajouté à `scripts/test_campaigns.sh`. Aucun test
historique supprimé, oracle retouché ou job de la matrice retiré.

## Qualification et reproduction

Vérifié localement : syntaxe Python du module modifié, `bash -n` du script.
Le compilateur Nim et le checkout complet ne sont pas disponibles dans cet
environnement. **Aucune exécution Nim, aucun rouge/vert natif local et aucune
empreinte de binaire local ne sont revendiqués.** Les tests natifs et les
trajectoires CLI doivent être effectivement validés par la CI sur le candidat.
Le SHA exact et l'état de cette CI sont consignés dans la PR.

Depuis un checkout propre et les dépendances épinglées :

```bash
git rev-parse HEAD
bash scripts/test_campaigns.sh
sha256sum build/campaign-tests/nimfactory
```

Exécution ciblée après compilation :

```bash
nim c -r --hints:off --warnings:off \
  -o:build/campaign-tests/test_verifier_recovery_evidence \
  tests/project/test_verifier_recovery_evidence.nim
python3 -B tests/service/test_compact_verifier_cli.py \
  "$PWD/build/campaign-tests/nimfactory"
```

Marqueur attendu du nouveau banc :
`NF_DETERMINISTIC_RECOVERY_EVIDENCE_OK automatic_retries=0 inference_spend=0`.
Ce marqueur seul ne prouve pas le succès : exiger les 11 tests `[OK]`, le code
processus 0 et la réussite du job, sans message `[FAILED]`.

## Correctif du banc après CI rouge

La CI `52846027308` du candidat `f2b0f781bf8855f4a58086727f7a87aeac53b09a`
compile le moteur et réussit onze jobs indépendants. `offline-campaigns`
échoue dans le test de mutations après contrôle ; `offline-suites` échoue
ensuite comme agrégat. Les trajectoires CLI situées après ce banc n'ont donc
pas été exécutées dans ce job.

Le défaut est dans l'attente du nouveau test : après mutation de la copie,
`verifyStepCriteria` déplace déjà le reçu exécuté dans
`details.invalidated_check_results` et vide les preuves actives. Le test
exigeait à tort que ce reçu reste actif aux côtés du refus hôte.

Le correctif ne modifie aucun fichier de production. Il conserve les quatre
injections et tous les contrôles de blocage. Il exige désormais :

- copie mutée : un seul refus actif, un seul reçu archivé égal au reçu complet
  du runner avant injection, observation brute lisible et archive conservée
  après sérialisation ;
- impossibilité de couvrir le contrôle avec cette archive, même si le champ
  global `ok` est artificiellement remis à vrai dans une contre-épreuve ;
- source mutée : reçu du contrôle conservé exactement, refus d'intégrité et
  source effectivement modifiée ;
- preuve étrangère ou observation absente : reçu conservé mais refusé, identité
  fautive observable, et refus hôte distinct ;
- indication du mode injecté dans les diagnostics d'assertion.

Les 11 tests restent obligatoires. Aucun oracle, plafond, SDK, pin, workflow
ou comportement de récupération ne change. Ce correctif doit être qualifié
par une nouvelle CI ; le succès des onze autres jobs du candidat précédent
n'est pas transféré au nouveau SHA. La compilation locale reste indisponible.

## Limites conservées

Le contrôle d'intégrité n'est pas une sandbox système et ne résout pas toutes
les courses avec un processus externe. L'empreinte est une liaison de preuves,
pas une signature ni une autorisation. La vérification tardive au moment de la
publication du snapshot reste un garde-fou distinct. Les échecs sans arbre déjà
accepté ne deviennent pas candidats à la révision via ce reçu. Les pièces
historiques des cas 7/46 de la campagne 19 ne sont pas récupérées par ce lot.
L'isolation des pannes par cible et la récupération active restent séparées.
Aucune nouvelle fiche payante, aucun fournisseur réel appelé, aucun pin SDK,
catalogue ou dépendance modifié. Aucune fusion automatique.
