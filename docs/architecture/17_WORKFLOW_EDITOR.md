# 17 · Gestionnaire graphique

[Sommaire](README.md) · Édition, compilation, contrôle et accessibilité

## Trois vues d’un workflow

| Vue | Modifiable | Donnée réellement enregistrée |
|---|---|---|
| Brouillon | Oui, avec historique d'annulation | Nœuds, ports, dépendances, dispositions et contraintes |
| Plan publié | Par création d'une révision | Graphe compilé et verrouillé sur ses capacités |
| Exécution | Commandes de pilotage uniquement | Événements immuables, preuves, baux et interventions |

Une exécution issue d'une recette et celle issue du composeur utilisent le même compilateur. « Publier » dans le gestionnaire signifie créer une version du workflow dans le projet. L'écran affiche « Valider le workflow » pour éviter la confusion avec une publication sur Internet.

## Modèle de nœud

Identité stable, catégorie, titre, obligations, ports typés, prédécesseurs, portée de fichiers, capacités, limites et politique de reprise. Les coordonnées, couleurs et groupes repliés sont enregistrés séparément. Chaque arête de données pointe vers un producteur explicite. Une arête d’ordre ne transporte aucune donnée.

Catégories de base : entrée, décision, action déterministe, production agentique, vérification, sous-plan, jonction, validation humaine, sortie. Les sorties d’erreur sont explicites. Une jonction obligatoire attend tous ses prédécesseurs applicables. Une branche ignorée doit disposer d’une preuve de non-applicabilité. Un contrôle terminal réussi clôt le flux en demandant le sceau du moteur. Il ne crée pas une nouvelle action à programmer.

### Exemple de manipulation

1. L’utilisateur insère une revue entre l’intégration E et le lancement F du parcours restaurant. Le brouillon conserve le plan actif comme parent.
2. Le service vérifie que la revue lit la sortie de E sans droit d’écriture et que F dépend encore de toutes les entrées requises. Afficher le coût estimé et les éléments qui seraient invalidés.
3. Une commande `workflow.publish` munie de la version attendue crée la révision. Si une autre modification a déjà été validée, présenter le conflit et conserver le brouillon.
4. Si F a déjà commencé, sa tentative conserve son ancienne identité. Enregistrer ses résultats pour diagnostic, mais lui interdire de rendre la nouvelle révision verte. Programmer la revue puis la requalification nécessaire.

### Mise en page native

Sur [GtkDrawingArea](https://docs.gtk.org/gtk4/class.DrawingArea.html), calculer le rang horizontal par longueur maximale depuis les sources. Dans chaque rang, ordonner par barycentre des parents puis identifiant. Mesurer la taille réelle des cartes, appliquer un intervalle initial de 32 pixels logiques et réserver un couloir aux connexions. Les positions manuelles restent stables. Un chevauchement demandé propose un déplacement vers la première zone libre.

Transformer les coordonnées écran vers le monde avec `(pointeur - origine) / zoom`. Utiliser la même géométrie pour dessin, sélection et zones de connexion. Gérer déplacement, zoom centré sur le pointeur, multisélection, recherche et recentrage. La vue liste expose toutes les opérations avec focus et libellés accessibles.

Les états affichent texte et icône en plus de la couleur. Distinguer « prêt », « en cours », « non exécuté », « en attente d'entrée », « contrôle refusé », « à revalider », « interrompu » et « livré ». Une réussite locale ne change pas le verdict de la mission.

**Acceptation.** Reconstituer le témoin à quatre nœuds de l’[audit](../qa/AUDIT_ARCHITECTURE_NIMFACTORY_2027-01-01.md). Chacun doit être sélectionnable par souris et clavier après zoom et redimensionnement. Vérifier création d'une arête, refus de cycle, publication, pause, reprise et fin. Répéter par CLI et comparer le plan et les reçus hors identifiants temporels. Une translation graphique n’invalide aucune preuve.

---

[← Studio natif en Nim](16_NATIVE_STUDIO.md) · [Sommaire](README.md) · [Serveur multiprojet →](18_MULTIPROJECT.md)
