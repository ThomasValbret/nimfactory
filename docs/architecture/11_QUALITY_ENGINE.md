# 11 · Preuves et contrôles

[Sommaire](README.md) · Couverture, qualité fonctionnelle et graphique

## Une preuve porte sur une question précise

Un contrôle externe reçoit une version de la mission, un manifeste d'arbre, un paquet éventuel, un environnement et une attente versionnée. Il retourne `passed, failed, skipped, unavailable, error` avec les observations brutes référencées. Seul `passed` satisfait une obligation. Une sortie tronquée est indéterminée pour un test d’exactitude. Une affirmation du modèle reste une proposition.

### Pyramide d’admission

| Niveau | Déclencheur | Observation requise | Refus typique |
|---|---|---|---|
| Q0 Intégrité | Toujours | Ensemble des chemins, contenus, types, bits exécutables, contrats, absence de mutation externe | Binaire sans droit d’exécution |
| Q1 Sémantique | Profil doté d'un analyseur | Analyse sur les options retenues | Import introuvable |
| Q2 Construction | Langage compilé ou paquet généré | Commande réussie et artefact attendu créé pendant cette tentative | Ancien binaire réutilisé après erreur |
| Q3 Unités | Règles isolables | Entrées positives, limites, refus et invariants | Cas limite oublié |
| Q4 Intégration | Plusieurs composants, stockage ou réseau | Aller-retour réel entre composants | HTTP 200 sans écriture |
| Q5 Comportement | Toujours | Scénario de bout en bout associé à chaque obligation requise | Texte visible uniquement en commentaire |
| Q6 Interface | Surface graphique | Parcours sur fenêtre réelle, clavier, erreurs et rendu | Bouton inaccessible ou champ masqué |
| Q7 Revue | Risque ou H09 | Preuve du traitement de chaque objection bloquante | Défaut reproductible encore ouvert |
| Q8 Livraison | Toujours | Paquet extrait dans une destination propre et testé avec les attentes finales | Tests verts sur un arbre antérieur |

Le plan compile la liste d’applicabilité avant l’exécution. Une règle non applicable reçoit un motif vérifiable. Un contrôle requis mais indisponible reste bloquant. La disponibilité d’une capacité ne change pas l’exigence.

### Conditions de clôture

```text
valid(e, r) =
  e.status == passed
  et e.provenance == exécuteur autorisé
  et e.subject == (missionVersion, treeHash, packageHash, targetId)
  et e.checkHash == r.checkHash et e.fixtureHash == r.fixtureHash

done =
  liste des obligations requises non vide
  et pour toute obligation requise, contrôles requis non vides et valides
  et Q0, Q5, Q8 satisfaits et aucune objection bloquante ouverte
  et version et manifeste de destination inchangés
  et aucune incertitude sur les effets de livraison
```

Le `RunStore` applique cette règle dans la transaction de clôture. Un résultat produit avant conditionnement peut guider la suite. Il ne valide pas à lui seul un paquet ultérieur. Réexécuter sur le contenu extrait les contrôles finaux, y compris les contrôles du code source lorsque la livraison comprend les sources. Toute modification du manifeste de destination exige une nouvelle qualification.

## Exemple complet de contrôles du restaurant

Préparer deux tables T1 et T2 dans une base jetable, horloge et date fixes, aucune donnée de production. Une vérification externe effectue les actions suivantes.

1. Lancer l’exécutable depuis un répertoire sans rapport avec le projet. Sélectionner la date. La liste est vide.
2. Inscrire Alice à 19 h 00 sur T1 sans téléphone. Retrouver la ligne par son identifiant, pas uniquement par le nom affiché.
3. Proposer Bob à 20 h 29 sur T1. Vérifier le refus et l’égalité des données métier avant et après. Répéter à 20 h 30 avec succès.
4. Inscrire Chloé sur T2 à 19 h 00 avec un numéro commençant par zéro. Fermer puis rouvrir le processus. Contrôler dates, nombre, téléphone et absence de doublons.
5. Introduire R5. À 19 h 00, aucune table libre. Annuler Alice. T1 doit réapparaître, T2 reste occupée. Vérifier à nouveau après redémarrage.
6. Rejouer deux demandes concurrentes sur une même plage libre. Attendre une réussite, un refus et exactement une nouvelle ligne persistante.

Une assertion de vue et une relecture indépendante du stockage répondent à deux questions différentes. Le harnais d’essai vit hors du dépôt candidat, avec droit d'accès minimal à la base d’essai. Les opérations du programme sont confinées à ses propres données.

## Qualité graphique

Sous affichage isolé, définir deux tailles initiales, 1280 × 800 et 1024 × 768, puis un facteur de mise à l'échelle élevé. Vérifier le focus, les raccourcis, le parcours sans souris, les libellés accessibles, le contraste du thème choisi, le retour après erreur, les textes longs et l’absence de chevauchement bloquant. Conserver capture, arbre d’accessibilité et séquence d’actions. Comparer les images en neutralisant les zones dynamiques documentées.

Pour les critères subjectifs, joindre une grille 0–2 sur hiérarchie visuelle, cohérence, lisibilité, réactivité perçue et compréhension des états. Ancrages : 0 empêche l’usage, 1 utilisable avec difficulté, 2 clair et cohérent. Un zéro déclenche une revue. Le score ne prouve aucune règle métier. Une appréciation contractuellement humaine reste en attente de son auteur.

**Témoins de refus.** T1 route en commentaire, T2 succès HTTP sans mutation, T3 clôture sans arbre, T4 LF erroné, T5 mutation après preuve, T6 oracle désactivé. Les six doivent être refusés même si le développeur et le réviseur annoncent le succès. Comparer au [témoin historique](https://github.com/ThomasValbret/nimfactory/blob/10a1b48c9404950ad531e198e226d9785a709b24/tests/project/test_witnesses_t1_t2_t3.nim).

---

[← Extension multilangage](10_LANGUAGE_PACKS.md) · [Sommaire](README.md) · [Revue et réparation →](12_REVIEW_AND_REPAIR.md)
