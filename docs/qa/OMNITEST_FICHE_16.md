# Fiche 16 — Séries indépendantes et preuve des écritures

## Point de départ

La [fiche 15](https://github.com/ThomasValbret/Omnitest/blob/295d4008b6a9c94b10fd9425a8ffd4d7f098ec97/runs/run-20261228T071256-e94a48e1d32aed89/evidence/attempt-20261228T071256-f06e50ae8053ac4b/2/nimfactory-summary.json) a livré 16 préqualifications et 2 agrégations sur 8. Les 18 destinations passent l’oracle externe. Une erreur HTTP 500 lors de la troisième invocation des intervalles A1 a suspendu le passage au rang 25. Les 31 cas suivants sont restés sans mesure. Les 140 envois soldés représentent 226 062 micro-USD estimés. Un envoi reste réservé pour 7 373 micro-USD. Ne pas modifier ce journal.

Les 17 cas comparables aux fiches 13 et 14 donnent respectivement 14, 16 et 16 réussites. Entre 14 et 15, MiMo B2 gagne une préqualification et GPT-OSS A1 perd une agrégation. La comparaison des 5 agrégations communes à 13 et 15 donne 1 réussite à chaque fois, sur des répétitions différentes. La fiche 15 ne permet donc pas de conclure à une progression générale.

## Hypothèses et changements

- **Couverture.** Chaque scénario dispose d’un sous-plafond scellé dans le registre commun. Une panne fournisseur attribuée à une série avec preuve de transport, réservation inconnue exactement retrouvée et destination préservée ferme cette série. Les autres séries admises continuent dans la même exécution. Le verdict global reste `unknown`. Les garanties et les cas d’arrêt global sont décrits dans [le contrat des campagnes](../CAMPAIGNS.md#isoler-les-séries).
- **Commandes.** Le planificateur et le réviseur peuvent corriger un catalogue de tests `unittest` à partir de cibles Python déjà désignées. Le moteur recalcule la seule correction acceptable, conserve les résultats attendus et refuse un changement de cible ou de contrôle. Les commandes ambiguës restent soumises à la validation complète. Les erreurs de révision conservent leur sous-motif. L’échec `deterministic_verify_failed` devient visible. Le verdict privé du cas 37 de la fiche 15 reste inconnu.
- **Écritures.** Après une absence d’effet confirmé et un contrôle de fichier exécuté en échec, le retour au codeur demande une écriture et une relecture dans le périmètre autorisé. Si la même base, le même arbre candidat, les mêmes cibles, critères et fichiers manquants se répètent, le moteur refuse une simple reformulation. Il demande une nouvelle répartition des écritures, une réaffectation ou un prérequis supplémentaire. Une réservation incertaine exige toujours une réconciliation.
- **Découpage.** Le premier essai hors ligne en mode patch a révélé que le moteur contrôlait les fichiers futurs dès la première écriture. Chaque étape intermédiaire vérifie désormais la présence de sa cible. La dernière vérifie aussi tous les contrôles d’origine, avant les étapes dépendantes. La livraison reste contrôlée à destination.

## Plan des 72 cas

Le [candidat](https://github.com/ThomasValbret/nimfactory/commit/523a95163a47d4ad4fbc03ab0a88d3b7a19c3c7d) est `523a95163a47d4ad4fbc03ab0a88d3b7a19c3c7d`, arbre `f853010b8d4815f575036d60edfbd24f0491f44c`. La fiche est sur [omnicards](https://github.com/ThomasValbret/nimfactory/blob/omnicards/omnicard-16.json). La préparation inscrit le scénario, la série, le mode et la position dans le plan ou le journal. Les numéros de cas changent car chaque cible passe de 7 à 9 scénarios.

| Rang | Série | Scénario | Mode | Plafond USD | Envois |
| --- | ---: | --- | --- | ---: | ---: |
| 1–24, intercalés | 1 | gate | tooled | 0,40 | 64 |
| 1–24, intercalés | 5 | recovery-double | tooled | 0,10 | 8 |
| 1–24, intercalés | 8 | gate-patch | json_patch | 0,40 | 32 |
| 25–32 | 2 | aggregate | tooled | 1,00 | 96 |
| 33–40 | 4 | merge-intervals | tooled | 0,75 | 64 |
| 41–48 | 9 | merge-intervals-patch | json_patch | 0,75 | 64 |
| 49–56 | 6 | recovery-median | tooled | 0,20 | 16 |
| 57–64 | 7 | recovery-aggregation | tooled | 0,50 | 32 |
| 65–72 | 3 | modify | tooled | 0,90 | 72 |
| Ensemble | | | | **5,00** | **448** |

Les plafonds s’appliquent aux huit passages de la série réunis. Au sein de chaque série, l’ordre est A1, B1, B2, A2, B3, A3, A4, B4 avec A = `gpt-oss:120b` et B = `mimo-v2.6-pro`. Un seul envoi à la fois. Les trois portes testent la création avec outils, la reprise sur une proposition défectueuse et la création par patch. Chaque mission dépend de la porte correspondant à la cible, au mode, au parcours et à la politique de livraison. Les 56 cas historiques gardent leurs corpus et oracles.

## Lecture des résultats

1. Vérifier les SHA du candidat et du reçu, le budget global, les sous-totaux, les réservations et les empreintes des traces. Ne pas additionner un sous-total à son parent. Une réservation ouverte n’est ni une facture ni une dépense nulle.
2. Séparer `qualified`, `failed`, `unknown`, `blocked` et `not_run`. Donner le nombre de livraisons qui passent l’oracle, les refus de plan et les refus avant livraison. Séparer les 24 préqualifications des 48 missions principales.
3. Apparier les intervalles par modèle et répétition sur les deux modes conclusifs. Comparer les désaccords, les envois, les jetons, les coûts et les interruptions. Les énoncés, oracles, fichiers initiaux et plafonds des missions sont identiques. Les modes peuvent produire des plans et des nombres d’étapes différents. Le passage dans un ordre fixe, la variabilité du service et les quatre répétitions par modèle limitent l’interprétation.
4. Suivre `command_case_diagnostics`, `unconfirmed_write_count`, `progress_reason`, `series_stopped` et la proportion de révisions qui aboutissent à une livraison. Un contrôle sans exécution ou une réponse de modèle seule ne valide rien. Ne pas extrapoler une absence d’erreur sur une série incomplète.

## Reproduction hors ligne

Linux x86-64, Nim 2.4.2, SDK fixé par `SOURCE_REVISION`. SHA-256 du binaire local compilé sur le candidat avec les options ci-dessous, `b69e9e6b52678f41355b6f4a0848b510f3197518f65c841a35c378d48f929dcd`. L’environnement de compilation peut modifier cette empreinte.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
git show origin/omnicards:omnicard-16.json > build/omnicard-16.json
bash scripts/fetch_sdk.sh
bash scripts/test_wave_a.sh
bash scripts/test_campaigns.sh
for test in test_step_sizing test_objective_pipeline test_reflection_loop test_m10_lotb_tooled_coder test_truncation_noop_recovery test_witnesses_t1_t2_t3
do
  nim c -r --hints:off --warnings:off -o:build/"$test" tests/project/"$test".nim
done
nim c -d:release -d:ssl --hints:off --warnings:off --parallelBuild:2 --nimcache:build/omnitest-cache -o:build/verified16 src/nimfactory_cli.nim
python3 -B tests/service/replay_omnitest_11.py build/verified16 build/omnicard-16.json
python3 -B tests/service/replay_omnitest_11.py build/verified16 build/omnicard-16.json --interrupt
```

Le premier rejeu utilise des réponses synthétiques et un tarif simulé sur serveur local. Les 72 cas passent avec 256 échanges, 16 corrections locales et 8 révisions. Le second injecte une erreur HTTP 500 après une création de fichier sur le premier cas d’intervalles avec outils. Il reste 64 qualifications, une interruption, 7 cas bloqués et une réservation ouverte sur 219 échanges. Dans les deux essais, le second lancement n’ajoute aucun envoi. Ces contrôles éprouvent l’exécution et la comptabilité. Les performances des modèles réels restent à mesurer.
