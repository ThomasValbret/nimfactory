# Fiche 17 — preuve discriminante et changement borné de codeur

## État et point de départ

Candidat à qualifier, non homologué tant que la CI complète et le rejeu hors ligne ne sont pas verts. Base main après PR 115 : `dac24e9d77be62f5e64555894fa26daf8a5060a8`. [Rapport natif 16](https://github.com/ThomasValbret/Omnitest/blob/edd984f603f756587f3b3b19bca5e694a349f5af/runs/run-20261228T144500-8079a4ef50818b9f/evidence/attempt-20261228T144500-327477063bd834b2/2/nimfactory-summary.json) : 49/72 qualifiés (24/24 portes, 25/48 missions), six livraisons refusées par l'oracle externe. L'isolement a permis de continuer après un HTTP 500 ; le plafond d'une autre série a interrompu des mesures.

## Hypothèses et portée

- Variation : le moteur exige deux entrées distinctes et des attentes mécaniquement incompatibles (codes de sortie distincts, sorties exactes incompatibles, JSON canoniques distincts ou sortie exacte contredisant une sous-chaîne exigée). Deux sous-chaînes différentes seules ne suffisent plus. C'est une condition nécessaire, pas une preuve formelle de couverture. La revue indépendante du brief et le CheckRunner existants restent les autorités. Aucun oracle n'est confié au codeur.
- Mode expérimental adaptive : les modes explicites de l'étape restent applicables, à défaut le mode natif est préféré si le mandat ne fixe pas autrement la route. Sur la première absence d'effet native attestée avec coût connu, identité stable et contrôle de fichier exécuté en échec, la révision de stratégie admise d'une seule cible non liée à un agent/profil explicite bascule vers json_patch. Même contrat, même cible, mêmes contrôles et mêmes dépendances. Les routes fixes ne changent pas. Une issue indéterminée, un appel inconnu, une réparation en cours, un contrôle en hold ou une portée multiple n'autorisent pas ce basculement. Le reçu public `adaptive_transition=tooled_to_json_patch` atteste la publication du plan adapté, non la réussite de la nouvelle écriture.
- Diagnostic : un arrêt de série avec exception budget_exhausted/phase budget expose series_budget_exhausted, sans transformer un cas unknown en échec certain ni divulguer l'exception.
- Nouveau transfert : graphe de dépendances en quatre fichiers, oracle externe vérifiant l'ordre topologique lexicographique, les cycles, entrées invalides, absence de mutation et tests unittest. Le pack 17 reprend les octets de l'oracle intervalles et son énoncé sans changement. Les références du pack historique restent intactes.
- Hors lot : génération de nouveaux tests indépendants par un agent distinct, redistribution dynamique des budgets, basculement multifichier et changement de modèle. Ne pas les revendiquer.

## Protocole candidat

Deux modèles fixes (A : gpt-oss:120b ; B : mimo-v2.6-pro), quatre répétitions par modèle, ordre A1 B1 B2 A2 B3 A3 A4 B4, un envoi simultané au maximum. 32 préqualifications et 64 missions, soit 96 cas dont les 72 précédents, 16 nouveaux cas de comparaison adaptative et 8 cas de transfert. Les plafonds par série portent sur les huit répétitions réunies ; plafond racine 5 USD (5 000 000 micro-USD) et 664 envois. Allocation sans redistribution.

| Série | USD | Envois |
|---|---:|---:|
| gate | 0,30 | 56 |
| aggregate | 0,70 | 96 |
| modify | 0,75 | 96 |
| merge-intervals | 0,45 | 64 |
| dependency-schedule | 0,70 | 96 |
| recovery-double | 0,10 | 8 |
| recovery-median | 0,15 | 16 |
| recovery-aggregation | 0,45 | 40 |
| gate-patch | 0,25 | 32 |
| merge-intervals-patch | 0,45 | 64 |
| gate-adaptive | 0,25 | 32 |
| merge-intervals-adaptive | 0,45 | 64 |
| Total | 5,00 | 664 |

Ordre des missions : aggregate, merge-intervals, merge-intervals-patch, merge-intervals-adaptive, recovery-median, recovery-aggregation, modify, dependency-schedule. Chaque mode possède une porte correspondante. Les scénarios partagent leur objectif et oracle, non leurs candidats ni preuves. Comparer les trois modes par paire modèle/répétition, en distinguant modes initial et effectif, basculements réellement publiés et livraisons attestées. Les plafonds et l'ordre changent par rapport à la fiche 16 : ne pas attribuer causalement les écarts globaux au moteur ou aux modèles. Garder les cas bloqués et inconnus au dénominateur, publier aussi les comparaisons sur paires conclusives.

## Gate hors ligne obligatoire

- `bash scripts/test_wave_a.sh`, `bash scripts/test_campaigns.sh`, suite CI complète, témoins T1/T2/T3. Le SDK reste épinglé par SOURCE_REVISION.
- Tests ajoutés : paires de sorties non discriminantes (dont chevauchement exact/sous-chaîne), transition native vers patch et refus d'issue indéterminée/profil/portée multiple, boucle CLI simulée avec oracle et zéro envoi au rejeu, contrat de porte distincte, projection diagnostique fermée, manifeste 96 cas, oracle de graphe avec mutants d'ordre/cycle/mutation/validation.
- Rejouer le corpus de référence 16 sans changer ses preuves. Préparation de la fiche 17 : source propre et SHA exact, 96 cas scellés, zéro appel fournisseur, 12 allocations. Vérifier également l'intégration Omnitest sur la version qui exécutera la fiche.
- Aucun appel réel autorisé par cette préparation. Le candidat ne doit pas être exécuté en campagne live avant CI et autorisation liée au SHA. À ce stade, tests ajoutés mais non exécutés localement (compilateur Nim et accès git direct indisponibles dans l'environnement de rédaction).
