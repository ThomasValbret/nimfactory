# Fiche 13 — Admission progressive des plans, réparation de couverture et généralisation

Base : `024e015be81ab096429bed2d08f145c8cf06bb89` (fusion de la PR 110 puis PR 111 documentaire). La [fiche 12](https://github.com/ThomasValbret/Omnitest/blob/5170b347a4788a0f0d279ba33460655223744d74/runs/run-20261227T073114-b4dcaf71843d95bf/evidence/attempt-20261227T073114-f44c2a49b9c251da/2/nimfactory-summary.json) a qualifié 36/48 cas, dont 5/16 missions autonomes et 15/16 reprises. Huit missions autonomes n'ont pas publié leur plan. Trois plans réparés en forme ont ensuite échoué à la revue de couverture. Deux reconstructions de catalogue ont révélé un refus python_entry. Le contenu privé des contrôles n'est pas accessible ; les tests ci-dessous reproduisent les classes de défaut et non les réponses exactes.

## Lot

- `contracts/plan_result.nim` : scan borné des objets du catalogue, premier code du codec pour chaque objet invalide, labels des champs inconnus et sonde des champs reconnus. Une sonde de diagnostic peut compléter temporairement un code de sortie absent pour détecter un argv invalide ; elle ne devient jamais un contrôle ni une réparation. Aucun champ connu n'est réécrit par le correcteur local. Chaque remplacement doit passer le codec ; la recomposition doit ensuite passer le compilateur de transport avant publication du reçu reconstructed. Admission domaine et revue indépendante restent obligatoires.
- `project/pipeline.nim` : une correction de format, puis au plus une réparation distincte d'une lacune de couverture pour un plan initial non publié, si la politique de campagne l'autorise, les réponses utilisées sont connues et facturables, le bail et le ledger l'admettent. Aucune relance d'issue inconnue. La réparation de couverture réutilise l'inventaire indépendant et conserve monotonement les contrôles, chemins et exclusions du contrat précédemment admis. Une nouvelle revue est obligatoire ; pas de troisième proposition sur une deuxième lacune. Conservation des identités et empreintes des réponses de format et de couverture.
- Les diagnostics publics distinguent model_failed, le rejet structuré du fournisseur, apply_failed et cinq causes de non-confirmation d'un candidat. Aucun changement de la condition d'éligibilité des réparations de candidats. Compteurs plan_format_repairs et brief_gap_repairs distincts ; vocabulaire public fermé, aucun alias ni texte de modèle.
- Pas de second compilateur, de nouvelle dépendance SDK ni de nouvel appel obligatoire pour un plan valide. Le découpage intégral inventaire → catalogue autonome → graphe référencé reste un chantier ultérieur. Cette tranche améliore le compilateur existant ; elle ne prétend pas diagnostiquer exhaustivement toutes les erreurs internes d'un objet.

## Protocole comparatif

Conserver exactement les packs historiques de la fiche 12. Ajouter un pack indépendant de missions principales (`--extra-pack`), scellé dans la même préparation, sous la préqualification end_to_end existante. Il contient une seule mission nouvelle : fusion d'intervalles fermés, API Python réutilisable, CLI JSON, validation des données, tests unittest et non-mutation de la liste d'entrée. L'oracle vit hors du candidat. Le corpus nouveau constitue un seul exercice inédit, répété huit fois ; ne pas assimiler son taux à une compétence universelle.

| Parcours | Préqualification | Missions principales | Cas sur 8 passages |
| --- | --- | --- | --- |
| end_to_end historique | hello | aggregate, modify | 24 |
| end_to_end nouveau | même préqualification | merge-intervals | 8 |
| recovery | recovery-double | recovery-median, recovery-aggregation | 24 |

Deux modèles inchangés : gpt-oss:120b, mimo-v2.6-pro. Quatre répétitions par modèle, ordre A1 B1 B2 A2 B3 A3 A4 B4, total 56 cas : 16 préqualifications, 16 missions autonomes historiques, 8 nouvelles missions autonomes, 16 reprises principales. Une seule inférence simultanée. Plafond commun 5 USD, 448 envois (8 par cas en moyenne, même ratio que la fiche 12), 8192 tokens de sortie et 32768 de contexte, timeout 120 s. Tout appel réel nécessite l'approbation du plan. La fiche Omnitest sur omnicards doit épingler le SHA exact du candidat.

Séparer les résultats historiques des nouveaux (7 lignes par passage au lieu de 6). Mesurer : admission initiale, erreurs par codec, correction de format et lacunes de couverture tentées/réussies, révisions et feedback, livraison par oracle, coût par mission qualifiée, refus de confirmation. Comparer les 48 cas historiques à la fiche 12, pas seulement le taux global des 56 cas. Zéro faux done, zéro écriture hors périmètre, zéro rejeu d'effet inconnu.

## Vérification

Nouveaux témoins obligatoires : catalogue multi-erreurs, sonde sans modification, remplacement invalide, doublon créé par recomposition, correction de forme puis réparation de couverture (succès et lacune persistante), comptabilité des deux réparations, projection des motifs fermés, scellement du pack supplémentaire et mutants de l'oracle.

Contrôle local Python exécuté sur les octets exacts de l'oracle (blob Git `70fcc42f25446a77525216e91b5fd944bc7ee438`) : candidat de référence PASS ; mutants fusion d'adjacences, booléens acceptés, mutation de l'entrée et tests factices tous refusés. Aucun modèle appelé.

```bash
export NIMFACTORY_ALLOW_NETWORK=0 NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build
git show origin/omnicards:omnicard-13.json > build/omnicard-13.json
bash scripts/fetch_sdk.sh
nim c -d:release -d:ssl --hints:off --warnings:off -o:build/nimfactory src/nimfactory_cli.nim
bash scripts/test_campaigns.sh
python3 -B tests/service/replay_omnitest_11.py build/nimfactory build/omnicard-13.json
```

Le rejeu étendu vise 56 qualifications, 16 corrections locales, 8 révisions de stratégie, 208 échanges synthétiques, zéro nouvel envoi au rejeu. Ces nombres sont les assertions du banc, pas des résultats mesurés. Compilation Nim et rejeu complet indisponibles localement ; CI requise. L'oracle ne démontre pas à lui seul un confinement système ni l'absence de tous effets de bord. Aucun appel fournisseur distant lancé.
