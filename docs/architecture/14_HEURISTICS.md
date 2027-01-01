# 14 · Heuristiques calculables

[Sommaire](README.md) · Paramètres, formules, décisions et cas limites

## Convention de calcul

Ces règles sont des **hypothèses de départ**. Elles servent à produire des décisions explicables et à programmer des tests aux frontières. Elles n’ont pas été ajustées sur les 28 essais. Une règle de permission, une preuve obligatoire, une incertitude sur un effet ou une limite dure s’applique avant tout score.

Les entrées sont attachées à une mission, une version de politique et des observations. `clip(x) = min(1,max(0,x))`. Durées en ms, coûts en micro-USD, tailles de contexte en tokens. Conserver les quantités physiques entières. Pour les scores, utiliser des points sur 10 000, arrondi au plus proche, les demis vers le haut, après le calcul complet. Pour les coûts réservés, arrondir au supérieur par envoi. À égalité appliquer la règle locale, puis l’identifiant lexical. Rejouer les décisions persistées avec leur politique d’origine.

## H01 · Classer la complexité

```text
C = 0,20 F + 0,20 D + 0,15 I + 0,15 U + 0,15 R + 0,15 V
F = clip(nombre de comportements distincts / 8)
D = clip(nombre de dépendances entre composants proposés / 6)
I = clip(nombre de frontières externes distinctes / 4)
U = clauses importantes non résolues / max(1, clauses importantes)
R = niveau de conséquence / 4
V = niveau de vérification / 4
```

Regrouper les reformulations d'un même comportement avant de compter. Utiliser un premier découpage par capacités, sans appeler un second planificateur. Les frontières comprennent base persistante, système externe, matériel et service distant. Risque R de 0 à 4 : lecture seule, écriture privée réversible, persistance de données, migration ou effet externe, perte irréversible possible. Vérification V de 0 à 4 : valeur pure, CLI, plusieurs modules, interface ou persistance, concurrence ou interaction de plusieurs systèmes. Retenir la classe la plus haute applicable.

| Intervalle | Route minimale | Exceptions |
|---|---|---|
| C < 0,25 | Directe | Exiger un contrôle local concret et un objectif univoque |
| 0,25 ≤ C < 0,60 | Structurée | Une frontière d’écriture partagée exige un port stabilisé |
| C ≥ 0,60 | Hiérarchique | Laisser les sous-plans lointains abstraits |

Une migration ou une décision de droits impose une revue indépendamment de C. Un signal inconnu est marqué comme tel. Calculer C avec ses bornes 0 et 1. Si les deux résultats mènent à des routes différentes, effectuer une sonde ou retenir provisoirement la plus prudente.

**Exemples.** Une CLI à un comportement, sans dépendance ni intégration, U=0, R=0,25 et V=0,25 donne 0,10. Pour le restaurant, six comportements, cinq dépendances, une base, une ambiguïté sur quatre, R=0,50 et V=1 donnent 0,6167. Le moteur peut préparer plusieurs sous-plans. Les six comportements prévus sont créer, consulter, modifier, annuler, vérifier la disponibilité et persister. Ce sont des estimations initiales à confronter à l’utilisateur.

## H02 · Clarifier sans interrompre inutilement

```text
perte_attendue = p_erreur × (temps_reprise + temps_travail_invalidé)
attente_nette = max(0, temps_réponse_estimé - temps_indépendant_disponible)
```

Poser la question si la perte attendue dépasse l’attente nette et si la réponse discrimine deux décisions. Utiliser une hypothèse réversible lorsque les coûts sont inconnus et le choix est local. Une opération irréversible, une autorisation manquante ou deux obligations contradictoires imposent la clarification ou le blocage de l'effet. Ne pas inventer une probabilité pour lever une interdiction.

Exemple en secondes : risque 0,4 de refaire 300 s, réponse attendue dans 150 s et 80 s de travail indépendant. La perte de 120 s dépasse 70 s d’attente nette. Poser la question et lancer les travaux indépendants. Sans réponse, garder les décisions dépendantes en attente.

## H03 · Découper une tâche

```text
charge = max(tokens_nécessaires / capacité_utile,
             durée_prévue / durée_cible_feuille,
             sorties_indépendantes / 3)
```

Décomposer si charge > 1, ou si deux interfaces non résolues empêchent la vérification locale. Première durée cible de laboratoire de 90 000 ms, profondeur maximale 3 sous la racine, 2 à 5 enfants par expansion. Ne pas produire d’enfant sans obligation, port ou preuve à lever. À la limite, tenter une sonde de réduction de portée puis demander une décision. Ne pas tronquer l'objectif. Exemple : 12 000 tokens nécessaires pour 8 000 disponibles donnent au moins 1,5.

## H04 · Paralléliser

```text
G = durée_séquentielle - (durée_parallèle + coordination + p_conflit × réparation)
```

Durée parallèle estimée par simulation des travaux sur les emplacements disponibles en tenant compte des dépendances et ressources. Pour deux travaux indépendants sur deux emplacements, elle vaut le maximum de leurs durées. Exiger G > 0 et la compatibilité des accès de [Exécution et intégration](06_EXECUTION_ENGINE.md). En l’absence d’historique des conflits, exiger des ressources disjointes et utiliser une borne prudente de coût de reprise.

Exemple en secondes : branches de 20 et 30, coordination de 4, probabilité de conflit 0,1 et réparation de 20. Gain 50 − (30 + 4 + 2) = 14. Une lecture croisée non stabilisée interdit malgré tout ce parallélisme.

## H05 · Prioriser le travail prêt

Calculer de la fin vers le début `L(i) = durée(i) + max L(successeurs)`, avec maximum vide nul. Seuls les travaux requis non terminés contribuent au chemin critique. Pour les travaux admissibles du projet sélectionné :

```text
priorité = 0,45 × L(i)/max(1,Lmax)
         + 0,25 × dépendants_libérés/max(1,dépendants_max)
         + 0,20 × incertitude_levée
         + 0,10 × clip(attente_ms/60000)
```

L'incertitude levée est la fraction des obligations bloquées que la sonde peut trancher. Une sonde de compilation de deux secondes qui évite cinq générations peut passer devant un travail plus long. À égalité préférer la date d'admission la plus ancienne. Les demandes de contrôle et de rapprochement disposent de leur propre voie prioritaire.

## H06 · Répartir entre projets

Pour chaque ressource rare maintenir un temps de service virtuel par projet. `Vnouveau = Vancien + unités_consommées / poids`. Même poids 1 au départ. Démarrer le projet prêt de V minimal. Lorsqu'un projet se réveille, aligner son crédit sur le minimum actif si son compteur est inférieur. Réserver les unités estimées et corriger à la fin avec la consommation réelle. Unités : ms de CPU pour compilation, ms d'occupation de place pour inférence. Ne pas additionner directement CPU, tokens et mémoire. La mémoire reste une contrainte d’admission.

Exemple : deux projets de poids 1 ont consommé 3 000 et 800 ms de compilation. Pour la prochaine place commune, choisir le second si ses témoins sont prêts et sa mémoire disponible. Une demande de pause reste prioritaire sur les deux.

## H07 · Choisir les fragments de contexte

```text
score = pertinence × fiabilité × actualité × utilité_marginale / (1 + tokens)^0,6
```

Insérer d’abord les éléments indispensables. Pertinence 1 pour le symbole ou diagnostic courant, 0,7 pour un voisin direct, 0,3 pour un rappel thématique. Fiabilité 1 pour le fichier ou le contrat courant, 0,7 pour une note corroborée, 0,3 pour une hypothèse. Actualité 1 pour une référence valide, 0 pour une révision invalidée. Utilité marginale = fraction des faits recherchés encore absents couverts par le fragment. Recalculer après chaque insertion jusqu'à saturation. Les contenus non autorisés sont éliminés avant notation.

Deux extraits de même valeur de 100 et 400 tokens donnent un avantage d’environ 2,29 au plus court. Préserver une définition complète si le fragment court perd une condition nécessaire. Un index de recherche ne constitue jamais une permission de lecture.

## H08 · Sélectionner un support

```text
S = 0,50 × couverture + 0,25 × fiabilité
  + 0,15 × compatibilité + 0,10 × économie_normalisée
```

Après filtrage des contraintes impératives, couverture = obligations servies / obligations pertinentes. Fiabilité = (qualifications réussies + 1)/(essais + 2), par version et famille de projet. Compatibilité = fraction des conventions souhaitées déjà respectées. Économie = `clip(1 - coût_support / coût_sans_support)` si les deux coûts sont connus et le dénominateur positif, sinon 0. Seuil initial de suggestion 0,70. Une couverture de 80 % autorise un fragment, jamais la suppression des 20 % restants. Un support inédit doit passer le protocole de [Bibliothèque de supports](08_SUPPORT_LIBRARY.md) avant exécution automatique.

## H09 · Décider de la revue

```text
risque_revue = 0,35 × conséquence + 0,25 × portée
             + 0,20 × nouveauté + 0,20 × déficit_de_preuve
```

Conséquence = R. Portée = `clip(modules affectés / 5)`. Nouveauté = fraction des capacités sans précédent qualifié. Déficit = obligations requises non vérifiées / obligations requises. Une obligation absente bloque indépendamment du score. Dès 0,45, solliciter une revue spécialisée. Toujours revoir les chemins de migration, de droits, de concurrence, de perte de données et de modification d’un contrôle. Une revue ne remplace jamais un test obligatoire.

## H10 · Progrès et classement des candidats

Écarter les candidats qui violent les droits ou détruisent une preuve de préservation. À exigences et oracles identiques, minimiser lexicographiquement le tuple suivant.

```text
(régressions_protégées, défauts_bloquants, obligations_non_prouvées,
 échecs_secondaires, taille_du_diff, identifiant)
```

La taille du diff n'intervient qu'à qualité égale. La réduction de taille seule ne justifie pas une nouvelle génération. Pour des versions de mission différentes, revalider d'abord les deux candidats sur le référentiel courant. Une nouvelle preuve, un contre-exemple plus précis ou la disparition d'une cause comptent comme information nouvelle. Une reformulation ne compte pas.

Une même signature de cause et de stratégie ne peut être rejouée sans différence observable. Après deux réparations locales infructueuses sur la même cause, imposer un changement de stratégie, une révision de contrat ou un arrêt explicable. Une instabilité teste d'abord le même arbre sans nouvelle génération.

## H11 · Choisir un modèle et décider de l’escalade

Estimer p par famille de tâche, langage, profil et version. À partir de 20 observations comparables, utiliser `p = (succès + 1)/(essais + 2)` comme estimation lissée et publier l'effectif. En dessous, appliquer la route qualifiée par défaut, sans déclarer un avantage statistique. Budget, droits, capacité de contexte et outils éligibles filtrent les options avant le coût.

Pour une politique à deux étages où A précède B, noter pB la réussite de B **conditionnellement à l’échec de A**.

```text
pSuccès = pA + (1 - pA) × pB
coûtAttendu = coûtA + (1 - pA) × coûtB
délaiAttendu = délaiA + (1 - pA) × délaiB
coûtParSuccès = coûtAttendu / pSuccès
```

Un dénominateur nul élimine la route. Garder les stratégies dans les limites de qualité et de délai convenues. À qualité statistiquement indiscernable, retenir la route la plus rapide, puis la moins chère. Sans séries appariées, ne pas déduire pB de ses succès isolés. Exemple : 0,70 puis 0,80 conditionnel donnent 0,94. Des coûts de 20 000 et 60 000 micro-USD donnent 38 000 attendus et environ 40 426 par réussite. La borne monétaire d’une tentative complète reste 80 000.

## H12 · Préserver la capacité de finir

```text
reste = plafond - réglé - réservé
admissible = borne_haute_du_prochain_effet + minimum_final_restant ≤ reste
```

La réserve de fin représente les contrôles et la livraison non encore couverts. La diminuer lorsqu’un de ces effets devient lui-même le prochain effet. Vérifier chaque plafond du projet, de la mission et de la tentative. Une durée ou un coût inconnu ne vaut pas zéro. Avec 100 000 restants, une émission de 75 000 et un minimum final de 30 000 est refusée. Ne pas réduire les preuves pour faire entrer la mission.

## Calibration et retrait

Conserver valeurs brutes, population de référence, version, décision et alternative sans envoi. Utiliser un lot d'apprentissage et un lot de transfert distincts par famille de projet. Comparer les seuils de part et d'autre des valeurs candidates. N'accepter un changement qu'après la qualification de [Qualification expérimentale](20_BENCHMARKS.md). Une modification de seuil produit une nouvelle version, applicable aux nouvelles missions. Un retour arrière sélectionne la politique précédente et conserve les traces.

---

[← Exécution et livraison](13_RUNTIME_AND_DELIVERY.md) · [Sommaire](README.md) · [Coût par application réussie →](15_ECONOMICS.md)
