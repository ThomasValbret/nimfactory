# PR #119 — correction de l'inspection des campagnes non qualifiées

Date : 30 décembre 2026. Base du correctif : `a4f59b9f5675fe49956ae041e24250f865957cf8`.
Code correctif : `e491aa99537fb91e1030e9e408651e89a71289ac`.

## Échec constaté

La [CI initiale](https://github.com/ThomasValbret/nimfactory/actions/runs/52788015604)
a validé onze jobs indépendants. `offline-campaigns` échoue dans les quatre
sous-cas de `test_campaign_case_bundle_cli.py` (refus d'oracle et HTTP 500,
chacun en `json_patch` et `tooled`), avant même l'appel du collecteur.
Le job de synthèse échoue par conséquence.

Le banc réutilisait `CampaignCLI.cli` pour `campaign inspect`. Ce helper de
parcours positif exige à la fois un code de sortie nul et `state.ok == true`.
Or `campaign inspect` retourne correctement 0 lorsqu'il a lu un journal,
même si la campagne enregistrée est non qualifiée. Dans les quatre témoins,
`state.ok == false` est précisément la propriété à préserver.

## Correctif et contre-épreuves

Un helper spécifique aux témoins négatifs contrôle maintenant le code de
sortie 0 de l'inspection, les schémas et la racine, puis exige `ok == false`
et le statut exact attendu (`unknown` après HTTP 500, `completed` après
le refus d'oracle). Le helper historique de réussite n'est pas modifié.

Toutes les assertions précédentes de conservation sont maintenues. Le banc
vérifie en plus :

- égalité intégrale entre le rapport de run et l'état inspecté avant export ;
- une réservation inconnue et un montant réservé strictement positif après
  HTTP 500, aucun oracle exécuté ni livraison déclarée dans ce parcours ;
- nombre exact de requêtes reçues par le serveur simulé ;
- état et octets du journal/ledger inchangés également après la seconde collecte.

Trois tests supplémentaires du helper couvrent les deux états négatifs
lisibles, le refus d'une inspection en erreur et le refus d'un verdict altéré.
Ils utilisent un processus simulé et ne constituent pas une qualification du
moteur compilé.

## Validation et limites

- Trois tests du helper exécutés localement avec processus simulé : réussis.
  Les classes ont été chargées par AST pour isoler ces tests des imports du
  dépôt indisponible localement ; syntaxe du module complet vérifiée.
- Aucun test historique supprimé, aucun verdict de production changé.
- Collecteur, moteur Nim, oracles, SDK, budgets et matrice CI inchangés.
- La CI complète du nouveau commit doit encore confirmer les quatre parcours
  sur le moteur compilé. Aucun résultat de la CI initiale n'est transposé
  automatiquement au nouveau candidat.
- Aucun fournisseur réel appelé et aucune fusion effectuée.

Reproduction dans un checkout propre avec les dépendances épinglées :

```bash
bash scripts/test_campaigns.sh
```

Exécution ciblée après compilation du binaire de campagne :

```bash
python3 -B tests/service/test_campaign_case_bundle_cli.py \
  "$PWD/build/campaign-tests/nimfactory"
```
