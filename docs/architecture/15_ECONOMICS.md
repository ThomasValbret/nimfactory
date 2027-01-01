# 15 · Coût par application réussie

[Sommaire](README.md) · Comptabilité, arbitrage et rentabilité

## Unité de compte

Une demande admise reçoit un identifiant économique unique. Les reprises, révisions et variantes restent attachées à cet identifiant. Un amendement apportant une précision au même résultat ne recrée pas un succès. Une nouvelle commande commerciale sur une application déjà livrée produit une demande d’évolution distincte. Séparer création et maintenance dans les rapports.

Pour la cohorte « application réussie », inclure les demandes de création depuis leur admission jusqu'à un horizon annoncé. Compter une réussite par demande si la livraison remplit les obligations de la cible. Une démonstration isolée, un simple téléchargement ou une préqualification ne constituent pas une nouvelle réussite. Si le contrat exige une preuve sur le poste, attendre `local_verified`. Publier les abandons et les dossiers encore ouverts avec leur coût engagé.

## Débit fournisseur

Les tarifs portent l’identité de facturation, le point de terminaison, le modèle, la date et l’unité. Une entrée obsolète déclenche une mise à jour autorisée ou un refus de la route payante. Les prix de l’ancien banc restent des paramètres historiques.

```text
coûtµ = ceil(((entrée - cache) × prixEntréeµ
             + cache × prixCacheµ + sortie × prixSortieµ) / 1 000 000)
```

Les prix sont en micro-USD par million. Cette formule s'applique à une offre dont les tokens en cache sont inclus dans l'entrée, avec une seule classe de sortie. Adapter le calcul aux unités effectivement tarifées. Ne pas additionner des tokens de raisonnement déjà inclus dans la sortie. Côté implémentation utiliser un entier suffisamment large et des opérations contrôlées. Refuser les montants négatifs et cache > entrée. Pour la réservation, ne présumer aucun bénéfice du cache.

Exemple historique pour 4 000 tokens d'entrée, dont 1 000 en cache, et 500 en sortie. Avec 750 000, 75 000 et 4 500 000 micro-USD par million, le coût estimé vaut 4 575 micro-USD. Le registre rapproche chaque émission, y compris les réponses tardives. Les remboursements éventuels n'effacent pas la ligne d'origine.

## Coût complet de la cohorte

| Poste | Règle d’attribution | Précaution |
|---|---|---|
| Inférence distante | Coûts physiques réglés, par tentative | Inclure les échecs et les appels de préparation |
| Inférence locale | Temps GPU ou CPU réservé, énergie et amortissement | Ne pas refacturer un GPU déjà inclus dans un prix de location |
| Compilation et tests | CPU-secondes et Go-secondes de mémoire | Distinguer ressources mesurées et capacité réservée |
| Stockage | Go-jours des dépôts, caches privés et artefacts | Répartir les objets mutualisés une seule fois |
| Réseau et services | Trafic sortant, services réellement consommés | Séparer mise en ligne et distribution d’un paquet |
| Exploitation | Quote-part des coûts fixes et assistance humaine | Déclarer la période, le taux d’utilisation et le dénominateur |

```text
coûtComplet = coûtsVariablesAttribués + quotePartFixe + assistance
coûtParApplication = somme(coûtComplet de toutes les demandes) / réussites
margeUnitaire = prixNetEncaisséParSuccès - coûtParApplication
tauxMarge = margeUnitaire / prixNetEncaisséParSuccès
```

Construire un seul inventaire de factures et d’amortissements. Pour un serveur loué à prix fixe, répartir la charge du serveur selon la part de temps pondérée de ressources de chaque cohorte. Les CPU-secondes servent alors de clé d’allocation. Ne pas les ajouter une seconde fois comme dépense. Afficher aussi le coût de la capacité inutilisée. Pour le calcul complet sur toute l'activité de la période, absorber les charges fixes entières.

Si le nombre de réussites est nul, afficher « aucune réussite, coût engagé X ». Quand des coûts restent inconnus, afficher la partie connue, la réserve et le nombre d’émissions en attente. Interdire toute promesse de marge exacte. Un prix de vente nul ne permet pas de calculer un taux de marge.

### Exemple fictif de dimensionnement

100 demandes de création aboutissent à 70 applications qualifiées. Les dépenses de période en USD sont de 21 pour les modèles distants, 14 pour un serveur incluant calcul et mémoire, 3 pour le stockage additionnel, 2 pour le trafic et 9 d’exploitation. Total 49 USD, soit 0,70 USD par réussite. À prix net hypothétique de 1 USD, la marge arithmétique est de 0,30 USD par application. Si 50 demandes seulement réussissent au même coût, la marge tombe à 0,02 USD. Aucune de ces valeurs ne constitue un tarif recommandé.

Pour comparer hébergement local de modèle et API, ventiler l'amortissement mensuel et les variables. Le seuil en demandes est `fixeLocal / (variableAPI - variableLocale)` si la différence est positive et la qualité comparable. Corriger la comparaison par réussite réelle si les taux divergent. Mesurer aussi la file GPU et son effet sur le délai.

### Ce que permet le banc actuel

Le [relevé JSON](reference/resultats.json) totalise 899 431 micro-USD de **coût modèle estimé** sur 28 missions autonomes dont 7 qualifiées, soit 128 490 micro-USD par réussite environ. La cohorte regroupe surtout des commandes et des transformations. Aucun coût de serveur complet ni prix comparable de livraison d’une application graphique n’a été mesuré. Les résultats disponibles ne démontrent donc pas une marge commerciale.

L’étude comparative avec [la facturation Replit](https://docs.replit.com/billing/ai-billing) fixera les mêmes prompts, le même critère de livraison, le temps humain et le périmètre de services. Toute campagne externe requiert un budget et un mandat distincts.

---

[← Heuristiques calculables](14_HEURISTICS.md) · [Sommaire](README.md) · [Studio natif en Nim →](16_NATIVE_STUDIO.md)
