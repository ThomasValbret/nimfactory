# Fiche 14 — Récupérer un plan refusé et isoler les réponses sans contenu

## Ce que mesure la fiche 13

Le [rapport Omnitest](https://github.com/ThomasValbret/Omnitest/blob/b82b01f69e633c3098495629d70d78110a766d2b/runs/run-20261227T211734-35d2ac87b4e9e627/report.json) indique un échec de la recette après 712,710 s. Le [reçu natif de la fiche 13](https://github.com/ThomasValbret/Omnitest/blob/b82b01f69e633c3098495629d70d78110a766d2b/runs/run-20261227T211734-35d2ac87b4e9e627/evidence/attempt-20261227T211735-229f674db01238c4/2/nimfactory-summary.json) conserve les 56 lignes et termine en `unknown`. Son empreinte SHA-256 vérifiée contre le [manifeste](https://github.com/ThomasValbret/Omnitest/blob/b82b01f69e633c3098495629d70d78110a766d2b/runs/run-20261227T211734-35d2ac87b4e9e627/evidence/manifest.json) est `459a4de49a8abef72ecf1d7beb9ff1a899d7caabceef7a3f142c1e6296415ffb`. Le candidat `014d79873927cb3e47ab0b3c013842df5f746965` et la fusion `ae433eb16f2f519e5570570e9f787267707a719c` ont le même arbre `93c4cce411a761cc6487638d51a3c6b7627252a1`.

| Parcours | Qualifiés | Échecs | Bloqués | Non lancés | Inconnus |
| --- | ---: | ---: | ---: | ---: | ---: |
| Préqualification autonome | 6 | 2 | 0 | 0 | 0 |
| Préqualification de reprise | 8 | 0 | 0 | 0 | 0 |
| Agrégation | 1 | 4 | 2 | 1 | 0 |
| Modification | 2 | 2 | 2 | 1 | 1 |
| Fusion d’intervalles | 0 | 4 | 2 | 2 | 0 |
| Reprise locale | 6 | 0 | 0 | 2 | 0 |
| Révision structurelle | 6 | 0 | 0 | 2 | 0 |
| **Total** | **29** | **12** | **6** | **8** | **1** |

Comparaison avec le [reçu de la fiche 12](https://github.com/ThomasValbret/Omnitest/blob/5170b347a4788a0f0d279ba33460655223744d74/runs/run-20261227T073114-b4dcaf71843d95bf/evidence/attempt-20261227T073114-f44c2a49b9c251da/2/nimfactory-summary.json). Apparier par modèle, répétition et scénario. La projection publique numérote les lignes par cible, alors que le moteur exécute les préqualifications avant les missions. L’ordre de chaque passage est `gate`, `aggregate`, `modify`, puis, depuis la fiche 13, `merge-intervals`, puis `recovery-double`, `recovery-median` et `recovery-aggregation`. Limiter la comparaison aux résultats `qualified` ou `failed` des deux côtés.

| Cas historiques appariés | Fiche 12 | Fiche 13 |
| --- | ---: | ---: |
| Préqualifications | 16/16 | 14/16 |
| Autonomie | 3/9 | 3/9 |
| Reprises principales | 11/12 | 12/12 |
| Total | 30/37 | 29/37 |
| Échanges sur ces 37 cas | 136 | 145 |
| Coût estimé en micro-USD | 176 615 | 151 029 |

La fiche 12 complète avait qualifié 36 cas sur 48. Les 11 cas historiques manquants de la 13 comprennent quatre blocages, six non-lancements et une issue inconnue. Leur absence dépend de la préqualification et de l’ordre d’exécution. La comparaison appariée décrit ce sous-ensemble sans établir de progrès général. Sur les missions autonomes conclues, GPT-OSS qualifie 2 cas sur 10 et MiMo 1 sur 3. Ces dénominateurs et la sélection différente empêchent de classer les modèles.

## Diagnostic et limites de preuve

- Neuf des dix échecs autonomes conclus surviennent avant la publication du plan. Les quatre essais conclus sur les intervalles sont dans ce groupe. Les huit corrections de forme observées, préqualification comprise, n’aboutissent à aucun plan publié. Le cas 3 atteint la revue, mais une lacune persiste après correction de couverture.
- Les corrections locales de catalogue sont refusées pour `python_entry` aux cas 2 et 23 et pour `patch_catalogue_invalid` aux cas 4 et 37. Le champ initial `other` est masqué. Un contrôle statique encapsulé comme une commande est une hypothèse testée hors ligne. Les clés originales ne sont pas connues.
- Les préqualifications MiMo 8 et 15 échouent respectivement sur `structured_output_invalid` et `check_catalog`, bloquant six essais autonomes. Le cas 30 reçoit aussi `structured_output_invalid` et le 32 termine sur `output_truncated`. Les préqualifications de reprise restent indépendantes.
- Au cas 38, le moteur livre après une révision, mais l’oracle externe refuse le résultat. Cette livraison reste un échec. La synthèse ne révèle pas l’assertion en cause. Au cas 45, le moteur a une étape terminée et une interrompue, sans livraison, avec `reconcile_candidate`. Conserver le journal historique sans le rejouer.
- Les 41 cas conclus ont des traces complètes, 153 échanges et 174 590 micro-USD estimés. Les deltas des compteurs concordent avec les métriques par cas. Au cas 45, sept envois supplémentaires sont soldés pour 4 660 micro-USD. Le registre totalise 160 envois soldés, 179 250 micro-USD et une réservation ouverte de 7 373 micro-USD. La dépense finale et les échanges physiques du cas 45 restent inconnus. La réservation ne constitue pas une facture.

## Correctifs et garanties

1. Un refus JSON structuré du plan initial compact peut utiliser l’unique réparation de format si la politique est activée. Le moteur vérifie le profil, l’appel, le reçu de normalisation, son empreinte, l’usage, le coût et le bail. Il repart du contexte d’origine sans recopier la réponse rejetée. Le registre réserve chaque envoi. Le plan proposé passe les validations et la revue indépendante. Le budget de correction de forme est épuisé même si la deuxième réponse est invalide.
2. Le planificateur distingue les contrôles statiques des commandes. Pour une enveloppe simple reconnue, le moteur fixe la seule valeur de remplacement admise. La réponse doit la fournir explicitement. Les chemins, les symboles et les commandes encapsulées sont conservés. Une correction locale ne peut transformer un test comportemental en vérification de présence. La recomposition repasse le compilateur de transport et les validations du plan.
3. Une réponse vide après appel natif peut être soldée si elle est terminée, sans appel d’outil et avec un coût connu et des compteurs cohérents. Le candidat modifié reste en inspection sans nouvelle révision automatique. Une issue incertaine exige toujours une réconciliation. Le banc reproduit cette classe de défaut, sans l’attribuer au cas 45.
4. La projection publique sépare l’issue du moteur, la portée de la vérification, le statut et le résultat de l’oracle, la première invocation indéterminée et la catégorie d’incomplétude de la trace. Les contenus de requête et de réponse, les chemins, les alias et les diagnostics libres restent privés.

## Vérification hors ligne

Révision de code `446efbe47a83ae47e2724d7b0163cc9a11a0869f`, arbre `8babf0dcd951d5a15695ca3ef89ba415745f8f2c`. Le binaire local de cette révision, compilé sous Linux x86-64 avec Nim 2.4.2, a pour SHA-256 `c54ba26c38f7f81f06a36dfd6c448d7a412c42a647c1c0728908ff1c89990dfa`. Le reçu documentaire est ajouté ensuite. La fiche désigne le commit final à vérifier sur un checkout propre. Les empreintes de binaire dépendent également de l’environnement de compilation.

Les témoins négatifs reproduisent avant correction la substitution refusée d’un catalogue mixte, le défaut de règlement sur réponse vide, l’absence de réparation après refus du JSON et l’envoi automatique après écriture inachevée. Les tests de campagne simulent aussi une réponse sans compteurs et une livraison refusée par l’oracle. Le rejeu complet utilise des réponses synthétiques préétablies et une tarification locale. Il vérifie l’exécution des 56 cas, les 16 réparations locales, les 8 révisions et le maintien du total à 208 échanges après rejeu. Il ne prédit pas la qualité des modèles distants.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
git show origin/omnicards:omnicard-14.json > build/omnicard-14.json
bash scripts/fetch_sdk.sh
bash scripts/test_wave_a.sh
bash scripts/test_providers.sh
bash scripts/test_campaigns.sh
for source in tests/project/test_witnesses_t1_t2_t3.nim tests/project/test_objective_pipeline.nim tests/qualification/test_plan_profile_results.nim tests/project/test_truncation_noop_recovery.nim
do
  nim c -r --hints:off --warnings:off -o:build/"$(basename "$source" .nim)" "$source"
done
nim c -d:release -d:ssl --hints:off --warnings:off -o:build/nimfactory14 src/nimfactory_cli.nim
python3 -B tests/service/replay_omnitest_11.py build/nimfactory14 build/omnicard-14.json
```

## Décision pour la fiche 14

Conserver les trois packs, les oracles, les deux modèles, l’ordre A1 B1 B2 A2 B3 A3 A4 B4, quatre répétitions par modèle, une seule inférence simultanée et les mêmes plafonds de 5 USD partagés et 448 envois. Il s’agit d’une campagne neuve, soumise à approbation. La fiche 13 demeure inchangée.

Examiner en premier le nombre de plans publiés après correction, les préqualifications par parcours et les qualifications autonomes par scénario. Comptabiliser séparément les livraisons refusées par l’oracle, les traces incomplètes, les cas bloqués et les issues inconnues. Mesurer aussi la dépense par parcours et vérifier qu’aucun rejeu ne répète un effet incertain. L’autonomie complète reste à démontrer.
