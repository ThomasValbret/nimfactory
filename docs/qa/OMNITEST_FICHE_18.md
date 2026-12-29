# Fiche 18 — admission unittest locale et preuve du routage

## Statut et sources

Lot de qualification, PR #117. Ne pas lancer de campagne payante avant validation de la CI complète et approbation du candidat épinglé. Aucune inférence réelle n'est autorisée par les tests de ce lot. La fiche Omnitest 18 porte le SHA exact du candidat ; les résultats de CI sont ceux de ce SHA, pas ceux d'une ancienne révision.

Base : `19d37b1c1ebc03d3e4d320fb3a5f828809d4aa26`, après fusion de la PR #116. Correctif initial : `2d8dbe324f2d28dca1bb886e7003cdae7fa8b997`.

Source de l'analyse : [rapport natif complet de la campagne 17](https://github.com/ThomasValbret/Omnitest/blob/7d8cb1ea72ff444056ddc45e17c0640b06ed94b0/runs/run-20261228T205108-c1a4cfe7f07f230a/evidence/attempt-20261228T205109-deb9651f733ee449/2/nimfactory-summary.json). Commit de preuves : `7d8cb1ea72ff444056ddc45e17c0640b06ed94b0` ; blob du rapport : `faa3b854b44497de4282abe96cf9c568f4f5450f`. Candidat exécuté : `c3a1fe35d5f065a58e671cc59d644b4e4a59cf68` ; SHA-256 du binaire : `d3733418291bcd92b5897a473fb976853a1b5580e1eaf72e57b318f4cf8f8f58`.

## Bilan de la campagne 17

Sur 96 cas prévus : 63 qualifiés, 16 échecs certains, 3 issues inconnues et 14 cas bloqués/non lancés. Les échecs certains comprennent 14 refus du moteur et 2 livraisons refusées par l'oracle indépendant. Le bilan natif reste `unknown`, non qualifié.

| Groupe | Qualifiés / prévus |
|---|---:|
| Préqualifications | 30/32 |
| Missions principales | 33/64 |
| Dont reprises locales et structurelles | 16/16 |
| Dont construction/modification autonomes | 17/48 |
| Corpus historique de 72 cas | 51/72 |

Le corpus historique était à 49/72 en fiche 16. Ce gain descriptif n'est pas une attribution causale : allocations, ordre et interruptions diffèrent. Les préqualifications historiques reculent de 24/24 à 23/24 ; l'autonomie historique passe de 11/32 à 12/32 ; les reprises passent de 14/16 à 16/16.

| Scénario principal | GPT-OSS 120B | MiMo V2.6 Pro | Total prévu |
|---|---:|---:|---:|
| Agrégation | 0/4 | 1/4 | 1/8 |
| Modification d'un projet existant | 4/4 | 2/4 | 6/8 |
| Intervalles, outils | 0/4 | 1/4 | 1/8 |
| Intervalles, patch JSON | 3/4 | 1/4 | 4/8 |
| Intervalles, mode adaptatif déclaré | 3/4 | 1/4 | 4/8 |
| Ordonnanceur de dépendances | 0/4 | 1/4 | 1/8 |
| Reprise locale | 4/4 | 4/4 | 8/8 |
| Reprise structurelle | 4/4 | 4/4 | 8/8 |

Tous les cas bloqués ou inconnus restent au dénominateur. Les trois HTTP 500 affectent GPT-OSS sur les cas 38, 40 et 41 ; ils arrêtent respectivement les séries agrégation, intervalles-outils et ordonnanceur. Chaque série laisse quatre cas ultérieurs non lancés, y compris ceux de l'autre modèle. Les deux autres blocages proviennent des portes de préqualification. La panne est corrélée à des sessions avec outils ; sa cause n'est pas démontrée.

65 livraisons sont déclarées par le moteur, dont 63 passent l'oracle. Les cas 36 et 84, tous deux étiquetés adaptatifs, échouent à l'oracle : 2/65, soit 3,08 %. Le rapport public ne contient pas les candidats ni les sorties détaillées permettant d'identifier leurs défauts fonctionnels exacts. La vérification indépendante reste donc un chantier ouvert ; le présent lot ne prétend pas résoudre ces deux défauts.

## Comptabilité et limites

Le ledger comptabilise 811 902 micro-USD (0,811902 USD), 444 envois réglés et trois réservations ouvertes de 7 373 micro-USD chacune, soit 22 119 micro-USD et trois envois réservés. Le plafond de 5 USD et 664 envois n'est pas atteint. Ces nombres sont des estimations du moteur, pas une facture.

Les cas aux métriques complètes totalisent 804 115 micro-USD et 431 échanges : GPT-OSS 152 387 micro-USD/191 échanges ; MiMo 651 728 micro-USD/240 échanges. Le solde de 7 787 micro-USD et 13 envois réglés appartient aux trois cas interrompus, dont les agrégats de métriques sont nuls dans le rapport. Il ne faut ni remplacer ces valeurs inconnues par zéro, ni additionner une réservation comme une facture définitive.

82 cas ont commencé. Leur travail propriétaire est indiqué préservé ; 79 traces sont complètes et trois incomplètes. Les cas non lancés n'apportent pas de preuve supplémentaire de préservation.

## Diagnostic et choix du lot

Trois missions exposent `unittest_target` (17, 58, 96) ; cinq missions principales s'arrêtent avant admission du plan (5, 17, 51, 58, 96). Le rapport ne révèle pas les argv rejetés : le support des sélecteurs locaux est une amélioration générale du contrat, pas la preuve que ces trois trajectoires particulières seront réparées.

Le mode déclaré `adaptive` ne prouve pas une exécution native suivie d'un basculement. Le planificateur recevait un exemple comportant explicitement `execution_mode=json_patch`, alors que la politique adaptative respecte ce choix explicite. Ce biais possible dans le prompt est corrigé ; sans reçu de route effectif, il serait incorrect d'attribuer les quatre succès adaptatifs au mécanisme de basculement.

Les préqualifications 23 et 85 sont refusées après une révision qui retire un contrôle en échec. La protection est conservée. Le cas 34 s'arrête sur une vérification déterministe en échec après trois étapes réussies ; la reprise générale après ce type d'échec reste à développer et n'est pas contournée.

## Modifications

1. Le contrat `command_case` admet des modules unittest locaux (`test_tool`, `tests.test_tool`), leurs fichiers .py explicites et `discover -s répertoire`. Au plus un `-v` ou `-q` est accepté. Les arguments restent inchangés ; les fichiers requis sont résolus et soumis aux contrôles de présence et de confinement du CheckRunner. Les chemins externes, traversées, options arbitraires, commandes inline et exécutables non autorisés restent refusés. Un simple code de sortie zéro ne devient pas une preuve comportementale.
2. L'exemple du planificateur ne prescrit plus `json_patch`. Un codeur sans mode explicite suit la politique hôte ; les choix explicites et la vérification déterministe sont conservés.
3. Les interventions projettent `execution_selected` et `execution_entered` depuis un reçu fermé. Une entrée dans une branche d'exécution n'est ni un envoi fournisseur ni une écriture confirmée. `not_entered` distingue un refus avant entrée ; une ancienne trace sans champ reste sans preuve, jamais reconstruite à partir du mode demandé.
4. Le reçu de refus de bail avant le codeur natif ne prétend plus que ce codeur a été invoqué.

Aucun changement de dépendance, SDK, permission, plafond budgétaire, oracle historique ou politique de relance. Les sorties privées ne sont pas projetées. La bascule adaptative reste bornée aux tâches mono-fichier éligibles et exclut toute issue inconnue.

## Qualification hors ligne

Commandes de reproduction sur un checkout propre avec les dépendances épinglées :

```bash
bash scripts/test_wave_a.sh
bash scripts/test_campaigns.sh
```

La CI exécute aussi les suites historiques, les profils et les témoins E2E. Les nouveaux tests couvrent les modules locaux/verbosity, les formes interdites, la conservation de argv, le caractère non comportemental d'un smoke test, les choix de route explicites/implicites et la projection fermée des diagnostics. Les scénarios CLI avec fournisseur simulé vérifient la transition outils vers patch sur absence d'écriture attestée, y compris sans mode explicite dans le plan, ainsi que l'absence de nouvel envoi au rejeu.

La création de cette note ne vaut pas validation de ces suites : voir les résultats CI attachés à la révision finale de la PR #117. Aucun résultat de simulation ne démontre à lui seul l'autonomie des modèles réels.

## Protocole de campagne 18

Conserver exactement le corpus de 96 cas, les deux modèles, quatre répétitions par modèle, l'ordre A1 B1 B2 A2 B3 A3 A4 B4, un seul envoi simultané, les 12 allocations et le plafond 5 USD/664 envois de la fiche 17. Le pack `omnitest-generalization-17` est conservé volontairement : il désigne le corpus, pas le numéro de campagne. Ne pas modifier les oracles ou ajouter de scénarios pendant cette comparaison.

| Série | Micro-USD | Envois |
|---|---:|---:|
| gate | 300000 | 56 |
| aggregate | 700000 | 96 |
| modify | 750000 | 96 |
| merge-intervals | 450000 | 64 |
| dependency-schedule | 700000 | 96 |
| recovery-double | 100000 | 8 |
| recovery-median | 150000 | 16 |
| recovery-aggregation | 450000 | 40 |
| gate-patch | 250000 | 32 |
| merge-intervals-patch | 450000 | 64 |
| gate-adaptive | 250000 | 32 |
| merge-intervals-adaptive | 450000 | 64 |
| Total | 5000000 | 664 |

Publier pour chaque mode les qualifications, refus moteur, rejets de l'oracle, blocages et issues inconnues ; distinguer route sélectionnée, route entrée, transition publiée et écriture confirmée. Mesurer les refus `unittest_target`, les plans admis et les envois/coûts par cas qualifié sans traiter les inconnus comme zéro. Les comparaisons par paire modèle/répétition doivent aussi afficher leurs cas exclus et leur raison.

Conditions de qualification technique : CI complète verte sur le SHA épinglé, aucun affaiblissement des contre-épreuves, rejeu sans envoi additionnel, préservation des réservations incertaines. Objectifs expérimentaux : maintenir les 16 reprises, retrouver les 32 portes, améliorer l'admission et rendre les trajectoires adaptatives effectivement observables. Une hausse du taux global sans preuve de route ne qualifierait pas le mécanisme adaptatif.

Restent hors lot : génération de nouveaux tests par un agent indépendant, réparation des deux candidats refusés par l'oracle (preuves privées manquantes), reprise générale d'un vérificateur déterministe, bascule multifichier, changement de modèle, isolement des budgets par fournisseur et redistribution dynamique des ressources.
