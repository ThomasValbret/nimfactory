# Lot 20d — raccordement de la récupération déterministe aux campagnes

## Identités et périmètre

Le lot 20c (`f5e1a13b3cb3fbf162e4c0be67de496dcc4996a7`, PR #122) est
qualifié hors ligne : [CI 52891388756](https://github.com/ThomasValbret/nimfactory/actions/runs/52891388756),
13/13 jobs verts ; les témoins d'isolation nouvelle et historique sont
effectivement exécutés. La PR #122 est prête pour revue, non fusionnée
au moment de la préparation du lot 20d.

La [PR #123](https://github.com/ThomasValbret/nimfactory/pull/123) reprend
cette base et ajoute le raccordement. Elle cible main car le workflow
`.github/workflows/ci.yml` ne se déclenche sur pull_request que vers main.
La différence cumulative inclut #122 jusqu'à sa fusion. Fusionner #122
en premier puis vérifier la base, la CI et le candidat exact de #123.
Aucune fusion effectuée par ce lot.

## Implémentation

- Contrat fermé : `scenario.verifier_repair`, booléen facultatif scellé.
  Absent/faux garde l'identité historique. Strict, livraison indépendante,
  sans défaut imposé, édition locale ou amendement. Préqualification
  compatible en plus du mode et du parcours.
- Recette : `--verifier-repair yes` autorise les parcours ordinaires du
  manifeste, gates compris ; les parcours à défaut imposé sont inchangés.
  L'autorisation vient de la recette approuvée, pas du pack de scénario.
- Le contrôleur crée l'enveloppe run avec l'autorisation existante
  `deterministic_repair_once`. Aucun changement du moteur de récupération,
  du broker, des budgets ou des oracles. La limite reste une tentative par
  projet ; ni réémission ni extension de mandat.
- La synthèse publique conserve la politique scellée et l'intervention
  `repair:deterministic`, verdict, limite et invocation observée par
  l'hôte. Un compteur broker n'est pas une preuve d'envoi physique.
  L'incertitude et l'absence de reçu ne sont pas transformées en réussite.
  L'oracle indépendant reste l'autorité de qualification de la campagne.

## Qualification

Le candidat de code `6a20084cffd1f426b95c430f18271e92f7c55eca` ajoute des vecteurs de contrat et de recette
et huit sous-cas CLI/HTTP simulé, dans les deux modes : réparation correcte,
incorrecte, non nécessaire et réponse HTTP 500. Ils doivent vérifier
l'autorisation inscrite dans le vrai command.json, le passage par le
moteur existant, les reçus de réparation, la livraison réellement vérifiée
par l'oracle, la réservation conservée et zéro envoi au rejeu. Toutes les
suites historiques sont conservées.

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

Pas de compilation Nim locale revendiquée. Attendre la qualification du
SHA exact de la fiche 20, puis sa fusion. Aucune campagne fournisseur
réel, aucun appel payant. Le protocole est dans
`docs/qa/OMNITEST_FICHE_20.md`. Les preuves privées des faux positifs de
campagne 19 restent à collecter auprès du testeur ; aucune correction
fonctionnelle de ces deux candidats n'est revendiquée.
