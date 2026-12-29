# Fiche 19 — admission des vérificateurs compacts et concurrence budgétaire

## Statut et sources

Candidat à qualifier, pas une homologation. Base après fusion de PR 117 :
`d18b6d48bf1eb99013b5e3e79d779ac751a0c7c8`, arbre
`c0202bcf44f6fc0470403eea0a9d6fd59749de49` (identique au candidat 18).
La fiche exécutable 19 de la branche `omnicards` doit pointer le SHA exact du
candidat dont la CI complète est verte. Ne pas autoriser de campagne payante
sur la seule base de ce document ou d'une PR fusionnée.

[Rapport natif de la campagne 18](https://github.com/ThomasValbret/Omnitest/blob/8096593133fc54fac0799cd25ac6b5adea65e4f1/runs/run-20261229T012544-74b71ad476065a4b/evidence/attempt-20261229T012544-b051d543aba4df69/2/nimfactory-summary.json).
Source exécutée : `a9ffbd29dac100da411e99a4216fa69992e98113`.
Binaire SHA-256 : `ad9650ec5c50bd9f53b17a819773a11d4a0e34af9d5f3a3a9f807b50b1f3dc5a`.
Le dépôt de restitution ne publie que le résumé et son manifeste, pas les
plans bruts, les argv privés ni les deux candidats refusés par l'oracle.
Les motifs précis de ces deux défauts fonctionnels ne sont donc pas établis.

## Analyse de la campagne 18

| Mesure | Fiche 17 | Fiche 18 |
|---|---:|---:|
| Qualifiés / tous les cas | 63/96 | 58/96 |
| Préqualifications | 30/32 | 30/32 |
| Missions principales | 33/64 | 28/64 |
| Reprises après défaut imposé | 16/16 | 16/16 |
| Construction / modification autonomes | 17/48 | 12/48 |
| Échecs certains | 16 | 26 |
| Issues inconnues | 3 | 1 |
| Blocages / non-exécutions | 14 | 11 |
| Livraisons déclarées / refusées par l'oracle | 65 / 2 | 60 / 2 |

Le score global baisse de 65,6 % à 60,4 % ; l'autonomie de 35,4 % à 25 %.
C'est un constat descriptif, pas une attribution causale au correctif précédent.
Quatre répétitions par modèle, réponses stochastiques, interruptions et limites
de série ne permettent pas un classement général des modèles.

| Mission principale | GPT-OSS 120B | MiMo V2.6 Pro | Total |
|---|---:|---:|---:|
| Agrégation | 2/4 | 1/4 | 3/8 |
| Modification | 4/4 | 4/4 | 8/8 |
| Intervalles avec outils | 0/4 | 0/4 | 0/8 |
| Intervalles par patch | 0/4 | 1/4 | 1/8 |
| Intervalles adaptatifs | 0/4 | 0/4 | 0/8 |
| Ordonnanceur de dépendances | 0/4 | 0/4 | 0/8 |
| Reprise locale | 4/4 | 4/4 | 8/8 |
| Reprise structurelle | 4/4 | 4/4 | 8/8 |

Les inconnus et blocages restent au dénominateur. Il y a 18 refus initiaux de
plan ; 17 portent `invalid_verifier` au début ou à la fin de leur parcours
(jobs 5, 10, 14, 16, 22, 29, 38, 40, 46, 52, 58, 64, 70, 76, 82, 86, 88).
Le job 94 est l'autre refus initial ; le job 62 rencontre aussi ce diagnostic
mais lors d'une révision après travail effectif. Un diagnostic initial ne
remplace pas le motif terminal : revue du brief, format ou commande peuvent
ensuite bloquer la réparation. Un `unittest_target` subsiste au job 40.

Les jobs 4 et 28 livrent un arbre refusé par l'oracle indépendant. Le travail
sur les tests sémantiques indépendants reste nécessaire ; ce lot ne prétend
pas corriger ces deux programmes ni garantir une couverture générale.

L'unique HTTP 500, au job 12, laisse une issue inconnue et bloque les sept
intervalles adaptatifs suivants. Il interdit à juste titre tout basculement
ou réenvoi automatique de cette tentative. Les six préqualifications
adaptatives exécutées entrent bien dans la branche `tooled` ; il n'y a encore
aucun reçu de transition adaptative publiée dans cette campagne.

Quatre autres non-exécutions : deux portes adaptatives (jobs 83, 95) et deux
ordonnanceurs (77, 89), par plafond d'envois de série. La série ordonnanceur
atteint aussi son plafond pendant le job 65. L'isolation reste par scénario,
pas par fournisseur : les deux modèles partagent les effets de ces arrêts.

Comptabilité : 861 615 micro-USD réglés, 7 373 réservés ; 503 envois réglés et
un réservé. Plafond racine : 5 000 000 micro-USD et 664 envois. Il ne s'agit
pas d'une facture et l'inconnu n'est pas zéro.

## Correctif moteur borné

Le compilateur du transport `nimfactory.plan-wire/0.1` complète uniquement :

- `assigned_role: verifier` exact + champ `execution_mode` absent :
  `execution_mode: deterministic_verify` ;
- `execution_mode: deterministic_verify` exact + champ `assigned_role` absent :
  `assigned_role: verifier`.

Aucune classification d'après un titre, aucune réécriture de valeur explicite
(y compris chaîne vide ou null), aucune suppression de cible, de profil,
de commande ou d'attente. La validation métier existante reste obligatoire.
Les plans historiques et les deltas de révision n'acquièrent pas ce défaut.
Le routage global `tooled` ne transforme jamais cette vérification en agent.

L'omission est un défaut de transport reproductible dans le code. L'absence
des plans bruts de la campagne 18 ne permet pas de prétendre qu'elle explique
chacun des 17 diagnostics observés. Les conflits explicites et les véritables
mandats d'écriture sur un vérificateur restent refusés.

## Réparation du témoin CI F14

[CI main en échec](https://github.com/ThomasValbret/nimfactory/actions/runs/52417826615) :
`offline-foundation`, job `162145846175`, SIGSEGV dans l'allocation de
`setupRunLedger` juste après `concurrentNearCeiling`. Les onze autres jobs
indépendants réussissent ; la synthèse échoue en conséquence.

L'ancien témoin transmet le même `FileBudgetLedger` à huit threads, en
contradiction avec le contrat du backend : façade ORC locale au thread,
autorité partagée par chemin. Le test ouvre maintenant une façade dans chaque
worker. Seuls chemins immuables et pointeurs vers scalaires/barrière passent
la frontière. Une barrière maintient les huit façades ouvertes simultanément.
Le lien exact entre cette mauvaise utilisation et le crash dépend encore de
la requalification ; aucun changement du ledger de production n'est effectué.

Huit cohortes exigent chacune deux réservations admises, six refus budgétaires,
autres erreurs interdites, montants exacts sur les quatre ancêtres, puis les
mêmes soldes après fermeture et réouverture. Les anciennes assertions de
comptage sont conservées et renforcées ; aucun témoin n'est désactivé.

## Qualification hors ligne obligatoire

```bash
bash scripts/test_wave_a.sh
bash scripts/test_campaigns.sh
```

La suite CI complète reste obligatoire, notamment les contre-épreuves contre
les faux succès et les témoins d'interruption/rejeu existants.

Nouveaux témoins : huit tests Nim de transport/admission, six parcours CLI
positifs (route explicite, rôle omis, mode omis, chacun en écriture native et
patch), un candidat incorrect refusé après vérification, absence d'inférence
pour le vérificateur, identité de plan inchangée et zéro envoi au rejeu.
Les nouveaux fichiers sont raccordés à `scripts/test_campaigns.sh` ; F14
reste dans Wave A. Aucun fournisseur réel n'est contacté par ces témoins.

À la rédaction : syntaxe Python contrôlée localement, pas de compilateur Nim
local. Ne pas présenter ces nouveaux témoins comme réussis avant leurs logs
CI. Le suivi de PR porte le résultat effectif et le SHA exact qualifié.

## Protocole candidat 19

Même corpus de 96 cas (32 portes + 64 missions), modèles, quatre répétitions
par modèle, ordre A1 B1 B2 A2 B3 A3 A4 B4, un envoi simultané, mêmes oracles et
packs que la fiche 18. Le pack `omnitest-generalization-17` reste intentionnel.
Aucun cas ni attendu historique n'est retouché.

Plafond monétaire inchangé : 5 USD, sans redistribution dynamique. Deux
quotas d'envois changent pour réduire la censure constatée : porte adaptative
32 vers 56, ordonnanceur 96 vers 128. Somme racine 664 vers 720. Ce changement
ne garantit pas l'achèvement de toutes les séries ; il ne relance aucun ancien
cas inconnu et ne modifie pas les plafonds monétaires.

| Série | micro-USD | Envois |
|---|---:|---:|
| gate | 300000 | 56 |
| aggregate | 700000 | 96 |
| modify | 750000 | 96 |
| merge-intervals | 450000 | 64 |
| dependency-schedule | 700000 | 128 |
| recovery-double | 100000 | 8 |
| recovery-median | 150000 | 16 |
| recovery-aggregation | 450000 | 40 |
| gate-patch | 250000 | 32 |
| merge-intervals-patch | 450000 | 64 |
| gate-adaptive | 250000 | 56 |
| merge-intervals-adaptive | 450000 | 64 |
| Total | 5000000 | 720 |

Rapporter séparément portes, reprises et production autonome ; conserver tous
les cas au dénominateur et publier les paires conclusives. Comparer les erreurs
d'admission, les routes réellement entrées, les basculements effectivement
publiés, les livraisons refusées par l'oracle, les coûts/envois par livraison
qualifiée et les motifs de censure. Les quotas ayant changé, ne pas attribuer
causalement un écart global au seul moteur.

## Limites maintenues

Pas d'oracles générés par un agent indépendant, pas de réparation des conflits
explicites de vérificateur, pas de réparation générale des contrôles
déterministes échoués, pas de bascule multifichier, de nouveau modèle ni de
quarantaine par fournisseur. SDK, dépendances, permissions, journal et ledger
restent inchangés. Cette préparation n'autorise aucun appel payant.
