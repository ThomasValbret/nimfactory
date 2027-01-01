# 03 · Compilation de l’intention

[Sommaire](README.md) · Obligations, hypothèses, ambiguïtés et amendements

## De la phrase au contrat

La fonction `compileIntent` reçoit le texte original, les documents explicitement fournis, la révision du dépôt, l’historique autorisé et le profil produit. Elle rend une version de `IntentSpec`, ses obligations, les ambiguïtés et les éléments écartés avec motif. Le moteur conserve le texte exact et ses offsets UTF-8. Il calcule les offsets sur les octets initiaux, jamais sur une reformulation du modèle.

1. **Capturer.** Enregistrer l'origine et l'identité des pièces. Séparer instructions de l’utilisateur, exemples, contenu non fiable du dépôt et politique de l’hôte. Ne transmettre aucune donnée sensible sans droit.
2. **Extraire sans modèle.** Conserver littéraux entre guillemets, commandes, noms, formats, limites, exemples d’entrée et de sortie, négations et unités. Signaler les contradictions explicites. Une règle de forme produit un indice, pas une décision métier.
3. **Proposer.** Si un formulaire typé ou une recette couvre déjà la demande, réutiliser sa projection. Sinon demander une seule analyse structurée au profil analyste. Il renvoie des clauses atomiques et leur provenance, sans fichier à générer ni commande shell.
4. **Réconcilier.** Chaque segment pertinent doit correspondre à une obligation, une hypothèse, un choix ouvert ou une exclusion motivée. Vérifier les exemples, valeurs, quantificateurs et exceptions contre le texte original. Les exigences explicites priment sur les conventions des recettes. Les permissions de l’hôte restent impératives.
5. **Décider.** Appliquer H02 de [Heuristiques calculables](14_HEURISTICS.md). Un choix bloquant suspend uniquement les travaux qui en dépendent. Les décisions réversibles sont visibles dans le reçu. Une incompatibilité de permissions n'est jamais transformée en consentement.
6. **Geler.** Publier une version immuable. Chaque obligation obligatoire possède un contrôle prévu ou un motif `missing_oracle` qui empêche la clôture. Les propriétés subjectives reçoivent une grille et, si nécessaire, une validation humaine déclarée dès l’admission.

### Ce qui doit rester attaché à une obligation

Identifiant stable, révision, texte normatif, origine et citation, caractère obligatoire, exemples positifs et négatifs, type de comparaison, ressources, contrôles et obligations dépendantes. Une hypothèse porte en outre son impact, sa réversibilité et le moment où elle devient coûteuse à changer.

| ID du scénario | Origine | Obligation | Observation décisive |
|---|---|---|---|
| R1 | Prompt initial | Créer et consulter une réservation | Créer sur une date, retrouver nom et horaire sur le bon jour |
| R2 | Réponse sur les tables | Exclusion par table pendant 90 minutes | Même table à +89 refusée, à +90 acceptée, autre table acceptée |
| R3 | Usage quotidien proposé et accepté | Retrouver les données au prochain démarrage | Fermer entièrement le processus puis relire la réservation |
| R4 | Réponse sur le téléphone | Champ facultatif conservé | Vide accepté, numéro avec zéro initial restitué à l’identique |
| R5 | Amendement | Montrer les tables libres à l'heure choisie | Les ensembles occupé et libre forment une partition des tables actives |

Le cas d’étude utilise des créneaux dans une journée locale choisie, des intervalles semi-ouverts et une liste de tables configurée. Les services de nuit et fuseaux multiples exigent une décision supplémentaire si demandés. Ces conventions appartiennent à cette mission. Elles ne deviennent jamais des règles du moteur.

### Contrôle de polarité

Pour un exemple positif de commande, l'absence de règle contraire implique une sortie réussie. En présence d’une valeur de retour inhabituelle explicitement demandée, conserver la citation. Comparer les dimensions séparément : statut du processus, stdout, stderr, effet dans l’état, validité de l’entrée. Le type `jsonValue` autorise les espaces sans perdre la distinction chaîne/nombre. `exactBytes` compare chaque octet, y compris LF. Choisir le comparateur le plus strict correspondant à la demande.

```text
admitCheck(obligation, proposition)
  si provenance absente ou référence périmée -> reject
  si exemple positif classé invalide ou statut contradictoire -> conflict
  si comparateur perd une propriété requise -> reject
  si une capacité manque -> unsupported
  sinon -> register(checkVersion, independentOwner)
```

Un conflit gèle le test. Le producteur du code ne peut ni éditer le contrôle de livraison ni redéfinir la demande. Pour un prompt ambigu sans vérité externe, l'hôte doit montrer les hypothèses et reconnaître la part de jugement. Une seconde opinion de modèle est un indice.

## Amendement en cours de travail

Pour « montre aussi les créneaux libres », créer R5 avec un lien vers R2. Ajouter la requête et la vue, conserver les réservations et les tests existants. Pour « les créneaux passent à 120 minutes », incrémenter R2 et invalider le calcul des disponibilités, ses consommateurs et les preuves correspondantes. Demander le sort des réservations existantes avant toute migration destructive. Une réponse arrivée sur l’ancienne version est enregistrée pour le coût, sans promouvoir le travail devenu périmé.

**Critères d’acceptation.** La reformulation « sans LF final » interdit une normalisation par trim. Un résumé ne perd pas le zéro initial du numéro. Un énoncé obligeant et interdisant le même effet demande clarification. Le refus d’une capacité ne supprime pas l’exigence. Une saisie équivalente avec nouvel identifiant est une nouvelle demande explicite, distincte du rejeu technique.

---

[← Moteur et poste Linux](02_SYSTEM_ARCHITECTURE.md) · [Sommaire](README.md) · [Planification adaptative →](04_PLANNING_ENGINE.md)
