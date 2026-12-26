# Fiche 10 et protocole de la fiche 11

## Ce que montre la campagne du 26 décembre 2026

La [synthèse du run 10](https://github.com/ThomasValbret/Omnitest/blob/80a587ac287999708156d1bd5caa2b52a3f2cefd/runs/run-20261226T042016-f46fb922f779571f/evidence/attempt-20261226T042016-01c2d5a2f5f5669a/2/nimfactory-summary.json)
porte sur le [candidat de la PR 108](https://github.com/ThomasValbret/nimfactory/commit/48596ab6c92b3975d7683ed8d51dad1b114ed787).
Deux des quatre préqualifications ont abouti. Quatre missions principales ont été bloquées.
Les quatre missions lancées ont échoué, deux à l’admission du plan d’agrégation
et deux après vérification de la médiane et refus de la révision.
Le journal compte 37 échanges et 67 734 micro-USD. Aucune correction locale ne
s’est déclenchée. Ces résultats ne permettent pas de départager les modèles.

Dans les témoins locaux, l’absence d’une fonction, une modification limitée
aux commentaires et le refus d’un import local pouvaient tous donner
`unexpected_exit`. Le module `stats` du dépôt initial est local et le contrôle
`python_stdlib_imports` le refuse à juste titre lorsqu’on exige exclusivement
des imports standard. Les preuves publiques de la fiche 10 ne permettent pas
de déterminer quel contrôle a échoué dans les deux missions de médiane.

## Révision après échec

Le moteur compare les étapes admises, leurs contrôles et les stratégies de leurs
prérequis. Une révision compacte, un plan complet et une proposition de delta
passent par la même comparaison. Renommer, permuter, changer les notes ou
modifier uniquement une branche indépendante ne suffit pas. Le moteur refuse
aussi de supprimer de toutes les étapes un contrôle déclaré qui vient d’échouer
à l’exécution. Le contrôle peut être transféré lors d’une décomposition.

Une nouvelle méthode dans `task_goal` peut ouvrir une tentative à graphe et
contrôles constants. La comparaison lexicale ignore les espaces, la ponctuation
et la casse ASCII. Elle ne prouve pas qu’une paraphrase exprime réellement une
nouvelle méthode. La politique de réflexion borne les tentatives. Chaque preuve
réutilisée reste soumise à la vérification du mandat, des contrôles et des
dépendances. Un mandat modifié doit être revérifié.

Pour les programmes Python autonomes, `python_project_imports` suit les sources
locales et les paquets avec `__init__.py` à partir de la racine du candidat.
L’analyse AST n’importe pas les sources, refuse les liens symboliques et borne
la visite à 128 fichiers, 256 Kio par fichier, 2 Mio au total. Elle rejette
les imports tiers non résolus et certaines constructions dynamiques.
Elle ne démontre ni l’absence d’effets de bord ni le comportement de la
résolution dynamique. Le contrôle historique des seuls imports standard reste distinct.

## Protocole de la fiche 11

Les deux parcours ont chacun une préqualification par modèle et répétition.
Un échec de préqualification bloque les deux missions principales de ce seul
parcours pour cette cible. Les limites communes de coût et les arrêts sur
effet ou facturation inconnus continuent à s’appliquer à toute la campagne.

| Parcours | Préqualification | Première mission | Seconde mission |
| --- | --- | --- | --- |
| `end_to_end` | Créer hello.py | Agrégation JSON multifichier | Étendre le dépôt existant avec la médiane |
| `recovery` | Corriger un double erroné | Corriger la médiane paire, préserver la somme | Rétablir la fonction publique aggregate en conservant la CLI |

Les trois scénarios et les oracles de bout en bout sont inchangés depuis
la fiche 10. Les trois autres viennent du [pack de reprise](../../tests/fixtures/campaigns/omnitest-recovery/scenarios.json).
L’hôte fournit le plan initial et une proposition fautive dans une copie isolée.
Ces entrées sont scellées et ne comptent pour aucun appel. La CLI doit observer
l’échec prévu sur cet arbre avant la première requête. Une proposition déjà
correcte, une vérification indisponible ou une erreur d’une autre nature ne
peuvent pas valider l’exercice. La correction locale ou la révision attendue doit
ensuite être tentée. La qualification exige une trace complète, une livraison et
la réussite de l’oracle externe sur la destination. Pour la médiane, distinguer
une correction locale vérifiée d’une livraison après recours à une révision.

Les deux modèles Ollama Cloud sont `gpt-oss:120b` (A) et `mimo-v2.6-pro` (B).
Quatre répétitions par modèle donnent huit passages dans l’ordre
`A1 B1 B2 A2 B3 A3 A4 B4`. Pour chaque passage, la synthèse range les six
cas dans l’ordre du tableau, ligne par ligne. Le contrôleur exécute d’abord
les seize préqualifications puis jusqu’à trente-deux missions principales.
Une seule requête peut être active. Les 48 cas partagent **5 USD et 384 envois**
au maximum, avec une fenêtre de 32 768 jetons et 8 192 jetons de sortie au plus.
Un prix absent pour l’un des deux modèles bloque la préparation.

## Lecture des résultats

- Comparer par parcours, par bras et par répétition les préqualifications, les
  missions lancées, les cas bloqués et les livraisons qualifiées. Rapporter
  séparément le taux sur missions lancées et la couverture des missions prévues.
- Pour chaque reprise, rapprocher `challenge`, `observed_challenge`,
  `local_repairs`, `auto_revisions` et le verdict de livraison. Un appel de
  réparation ne garantit pas la réussite de la correction.
- Dans les interventions, `check_family` désigne le premier contrôle en échec,
  `failed_checks` leur nombre. Examiner `local_repair_skip`, `objective_detail`,
  `progress_reason` et `feedback_attached` lorsque ces champs sont disponibles.
  Les textes, le code, les arguments et les sorties observées restent privés.
- Les exercices sont publics et répétés. Ils permettent de suivre les
  régressions et d’isoler le mécanisme de reprise. Le parcours de bout en bout
  reste la mesure de l’autonomie depuis une demande en langage naturel.

## Vérification hors ligne

Sur le commit exact de la fiche, récupérer la carte depuis la branche
`omnicards` et utiliser les versions épinglées des dépendances.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
git show origin/omnicards:omnicard-11.json > build/omnicard-11.json
bash scripts/fetch_sdk.sh
nim c -d:release -d:ssl --hints:off --warnings:off -o:build/nimfactory src/nimfactory_cli.nim
python3 -B tests/service/test_campaign_cli.py build/nimfactory CampaignCLI.test_independent_recovery
python3 -B tests/service/test_omnitest_recipe.py
python3 -B tests/service/replay_omnitest_11.py build/nimfactory build/omnicard-11.json
```

Le rejeu utilise des prix et des réponses HTTP synthétiques sur la boucle
locale. La vérification, les outils, Git, le budget et les oracles sont réels.
Le témoin positif exige 48 qualifications, 16 corrections locales, 8 révisions,
168 échanges simulés et zéro envoi supplémentaire au rejeu. Les contre-épreuves
font échouer successivement les deux préqualifications et vérifient le maintien
du parcours indépendant. Ces essais ne mesurent pas la performance des modèles.

Pour la campagne réelle, suivre la [procédure Omnitest](../OMNITEST.md)
et vérifier la fiche, le SHA et le plafond avant de valider le plan.
