# Omnitest — fiche 20 : récupération du vérificateur et isolation des cibles

## Objet et autorisation

Candidat exact : champ `version` de `omnicard-20.json` sur la branche
`omnicards`. Ne lancer qu'après fusion et CI verte du candidat, vérification
de l'arbre de main et approbation explicite du plan de recette. Ne pas utiliser
un binaire d'une autre révision. La préparation ne nécessite aucun appel
au modèle. La campagne live reste à la charge de l'opérateur autorisé.

Le lot 20d raccorde les mécanismes 20b2/20c. En campagne 19 : 64/96 qualifiés,
17/48 constructions/modifications autonomes, 3 issues inconnues et 18 cas
bloqués. Deux livraisons refusées par l'oracle restent à diagnostiquer à
partir des preuves privées ; ce lot ne prétend pas les corriger.

## Corpus et limites

96 cas : mêmes 12 scénarios et mêmes 8 cibles déclarées que la fiche 19,
mêmes briefs, seeds et oracles. GPT-OSS 120B et MiMo v2.6 Pro, quatre
répétitions chacun, ordre A1 B1 B2 A2 B3 A3 A4 B4. 32 préqualifications,
64 missions principales. 24 parcours à défaut imposé conservent leur
mécanisme historique. 72 parcours ordinaires (24 gates, 48 missions)
autorisent une réparation déterministe bornée. Aucun défaut live injecté
spécifiquement pour provoquer celle-ci ; les tests hors ligne injectent le
défaut et exercent le vrai moteur avec serveur HTTP loopback.

Paramètres de la fiche 19 inchangés, sauf `verifier-repair=yes` et
`isolate-targets=yes`. Budget partagé 5 USD maximum, 720 envois maximum,
12 enveloppes de série inchangées, parallélisme 1. Les réservations inconnues
restent ouvertes et incluses aux plafonds. Ni recharge, ni basculement de
modèle au sein d'un projet, ni replay d'une tentative incertaine.

## Qualification préalable

```bash
bash scripts/test_campaigns.sh
python3 -B tests/service/test_omnitest_recipe.py
```

Exiger tous les jobs de CI verts, dont les tests CLI d'autorisation par le
manifeste dans les modes json_patch et tooled (correctif correct, incorrect,
absence d'échec, HTTP 500). Le programme fautif ne doit jamais être livré ;
l'oracle indépendant doit accepter le candidat corrigé. Les tests de
l'isolation A/B/A répété doivent conserver le quota partagé et le rejeu à
zéro envoi. Aucun appel réel dans cette préqualification.

## Analyse de la campagne

- Publier la synthèse expurgée et les empreintes exactes ; conserver côté
  testeur les preuves privées pour les échecs. Exporter sur consentement
  les dossiers de cas par le collecteur du lot 20a, sans rejouer les oracles.
- Comparer les 96 positions aux campagnes 18/19, en distinguant qualifié,
  failed, unknown, blocked et not_run. Ne pas retirer les bloqués du
  dénominateur. Séparer prequal, missions ordinaires et défauts imposés.
- Sur les 72 autorisations, compter les échecs déterministes observés, les
  interventions `repair:deterministic`, les verdicts de réparation,
  les livraisons et les refus de l'oracle. Un cas autorisé n'est pas une
  récupération exercée. Un succès du réparateur n'est pas une livraison.
  Examiner les refus préclaim et la limite d'une tentative par projet.
- Sur les incidents, distinguer `series_stop_scope=effective_target` et
  `series_stop_scope=series`. Comparer les résultats de l'autre modèle
  dans la même série et les répétitions bloquées. Vérifier les réservations
  inconnues et les plafonds racine/série ; pas de somme parent+enfant.
- Les deux changements simultanés et les variations de modèles limitent
  toute attribution causale. Si aucune réparation n'est exercée, le gain
  de récupération réelle n'est pas établi. L'isolation ne prouve pas une
  indépendance physique des fournisseurs.

La qualification hors ligne est un préalable, pas une homologation de
l'autonomie générale. Aucun appel fournisseur réel réalisé par ce lot.
