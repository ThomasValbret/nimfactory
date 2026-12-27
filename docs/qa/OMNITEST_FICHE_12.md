# Fiche 12 — Révisions de stratégie à contrôle constant

Base : a86603e372c932e2c18290209eac02fe8c59d759 (fusion PR 109). Les résultats de la fiche 11 sont consultables dans [la synthèse native](https://github.com/ThomasValbret/Omnitest/blob/a3e4c247ba4e214811bda78f24dbd8a0cf2a3c69/runs/run-20261226T072342-adf9237888a6af78/evidence/attempt-20261226T072342-53a6c48ee66ce3d5/2/nimfactory-summary.json). Autonomie 1/16, reprise 13/16, préqualifications 16/16, corrections locales vérifiées 16/16. 247/384 envois, 401411 micro-USD estimés, zéro réservation restante. Les causes privées des refus de plans et des échecs de publication ne sont pas toutes connues.

## Changement ciblé

- `reflection.nim` : format de transport nimfactory.strategy-revision/0.1 limité à la version active, l'identité de l'étape écrivain en échec, task_goal et change_notes. L'hôte reconstruit les étapes depuis les mandats effectifs persistés et reprend le contrat d'objectif actif. Aucun contrôle, fichier, profil, dépendance ou champ de preuve provenant du delta ne peut s'y ajouter. Ce format est réservé aux révisions automatiques sans amendement ni précision opérateur, en planification compacte.
- `pipeline.nim` : alternative proposée seulement quand l'hôte l'admet, parcours normal d'admission, progression, revue et conservation des preuves inchangé. Le modèle peut encore proposer un plan complet lorsque la structure doit changer.
- Les erreurs de parsing d'une révision (y compris les invalidations malformées) peuvent désormais faire l'objet d'une unique correction si la politique de campagne l'autorise, si la réponse est admise et son coût connu. Aucun retry sur effet inconnu. Après réparation, revue indépendante obligatoire comme auparavant.
- Le prompt compact distingue l'absence de dépendances externes des interdictions explicites d'imports locaux. Aucun remplacement automatique d'un contrôle et aucun assouplissement de l'oracle.
- `revision_format` est une catégorie publique fermée dans les diagnostics d'intervention, sans texte du modèle. La comparaison de stratégies reste lexicale et ne prouve pas une différence sémantique.

## Protocole comparatif

Fiche 12 : corpus, modèles, ordre A1 B1 B2 A2 B3 A3 A4 B4, limites de contexte et coût identiques à la fiche 11. Quatre passages par modèle, deux parcours indépendants, 16 préqualifications et 32 missions principales (48 cas au total), 384 envois maximum, enveloppe commune 5 USD. Aucun changement de modèle, d'oracle ou de SDK. Aucun appel distant autorisé par cette publication. La fiche Omnitest sur omnicards doit épingler le SHA exact du candidat.

Séparer les taux sur les missions prévues et lancées. Comparer les échecs d'admission, les stratégies inchangées, les formats de révision consommés, les réparations tentées et réussies, les révisions publiées, les preuves conservées, les livraisons vérifiées, les envois et les coûts. Ne pas assimiler les résultats synthétiques à une performance modèle. Aucun faux done ni effet inconnu accepté ; aucun oracle affaibli.

## Contre-épreuves et reproduction

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
git show origin/omnicards:omnicard-12.json > build/omnicard-12.json
bash scripts/fetch_sdk.sh
nim c -d:release -d:ssl --hints:off --warnings:off -o:build/nimfactory src/nimfactory_cli.nim
python3 -B tests/service/test_campaign_cli.py build/nimfactory CampaignCLI.test_strategy_revision_is_scoped_and_format_repair_bounded
python3 -B tests/service/test_campaign_cli.py build/nimfactory CampaignCLI.test_independent_recovery
python3 -B tests/service/test_omnitest_recipe.py
python3 -B tests/service/replay_omnitest_11.py build/nimfactory build/omnicard-12.json
```

Le nouveau témoin teste la livraison après delta, le refus d'une version périmée, d'une écriture hors périmètre, d'une cible étrangère, d'une stratégie inchangée et le plafond d'une réémission d'invalidations malformées. Le rejeu complet vise 48 qualifications, 16 corrections locales, 8 révisions de stratégie, 168 échanges synthétiques et zéro nouvel envoi au rejeu. Ce sont des attentes, pas des résultats mesurés. Compilation locale Nim indisponible dans cette session ; qualification CI obligatoire. Le banc n'autorise aucun appel cloud.

## Limites

Ce lot ne généralise pas encore la réparation locale aux candidats multifichiers (le contrat RepairInput reste monofichier). Le corpus est volontairement identique afin d'isoler le changement ; il ne démontre pas la généralité. Les corrections sémantiques de configuration nécessitent une future politique qui conserve l'obligation originale et soumet le changement de contrôle à une revue indépendante. Le format réduit la quantité de JSON demandée, mais aucun gain de tokens n'est revendiqué avant mesure. Les révisions structurelles complexes restent sur le parcours complet. Les réponses rejetées au niveau du broker et les issues inconnues ne deviennent pas réessayables.
