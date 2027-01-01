# 06 · Exécution et intégration

[Sommaire](README.md) · Ordonnancement, baux, parallélisme et reprise

## De la file d’attente au candidat

Un travail est prêt si ses entrées sont liées aux versions attendues, ses prédécesseurs ont produit les sorties requises, sa politique est toujours active et l’environnement est disponible. La file distingue attente de données, de capacité, de droit, de budget et d’utilisateur. Ces motifs deviennent des observations visibles dans Studio.

```mermaid
sequenceDiagram
    participant S as Ordonnanceur
    participant R as RunStore et budget
    participant A as Agent ou outil
    participant Q as Contrôle indépendant
    S->>R: Acquérir travail et epoch sur la base H0
    R-->>S: Bail et mandat
    S->>A: Candidat privé issu de H0
    A->>R: Intention d'envoi et réservation
    R-->>A: Autorisation physique unique
    A->>R: Observation et usage
    A-->>S: Candidat H1 et accès observés
    S->>Q: Vérifier candidat et portée
    Q-->>R: Preuves sur H1
    S->>R: Intégrer si base et epoch valides
    R-->>S: Nouvelle pointe et travaux invalidés
```

Le flux d’autorisation de l’agent est médié par le courtier. Le processus du logiciel généré n’a aucun accès à la base de contrôle.

## Règle de concurrence

Pour chaque travail i, définir Ri comme les fichiers lus, répertoires énumérés, absences attendues et contrats consommés. Wi contient les chemins créés, modifiés, renommés ou supprimés. Un renommage consomme l’ancien et le nouveau chemin. Les accès aux ports, bases temporaires et caches mutables sont des ressources explicites.

Deux travaux i et j peuvent écrire en parallèle si aucun n’est ancêtre de l’autre, si Wi ∩ (Rj ∪ Wj) et Wj ∩ (Ri ∪ Wi) sont vides et si H04 de [Heuristiques calculables](14_HEURISTICS.md) est positif. Résoudre recouvrements de répertoires, alias, casse et chemins normalisés avant ce test. Une portée inconnue impose l’exécution séquentielle. Deux lectures d’un même instantané peuvent coexister.

```text
dispatch(snapshot)
  ordonner les projets par l’équité de H06
  calculer les feuilles prêtes et leur priorité H05
  pour chaque feuille dans cet ordre
    refuser les conflits et les capacités épuisées
    acquérir transactionnellement la feuille sous version attendue
    démarrer le travail privé seulement après confirmation
  si aucune feuille admissible et aucune activité
    expliquer les attentes ou signaler un graphe incohérent
```

### Gestion des effets

- Écrire l'intention et la réservation avant le premier octet émis. Un seul détenteur du bail peut marquer l'effet comme parti. Une fois cet état durable atteint, un décès ne prouve plus l'absence d'envoi.
- Réglage initial de laboratoire : bail de 30 s, renouvellement toutes les 10 s. Utiliser une horloge du serveur et stocker l'identité de démarrage. Après redémarrage, rapprocher les effets engagés avant réattribution.
- Un retour d’ancien epoch peut renseigner le coût physique une seule fois. Il ne valide ni une modification ni un verdict. Une issue incertaine garde sa réservation. Les travaux qui n’en dépendent pas peuvent continuer dans la capacité restante.
- Écriture d'artefact en répertoire privé, calcul du manifeste, synchronisation durable puis promotion conditionnelle de sa référence. Un orphelin sans référence active est collecté après le délai de rétention.

## Fusion déterministe

1. Créer un arbre privé par tentative avec cache de compilation et données d’essai indépendants. Capturer l’arbre de départ, y compris les fichiers utilisateur pertinents non suivis. Une exclusion est déclarée, jamais implicite.
2. En fin de tâche, rapprocher les accès observés du mandat. Invalider tout résultat hors portée. Si l'exécution ne permet pas de borner les lectures, exiger une base inchangée pour l’intégration.
3. Intégrer les sorties d’un front dans l’ordre stable des dépendances puis des identifiants. Chercher les préimages sur la pointe courante. Sur lecture obsolète, reprogrammer les consommateurs concernés. Sur deux modifications incompatibles, conserver les candidats et ouvrir un travail de résolution.
4. Construire une nouvelle pointe dans une zone temporaire. Faire les tests de composition, promouvoir la référence avec comparaison de version. Si la pointe a changé, ne rien écraser et recommencer la vérification des préimages.
5. Les contrôles locaux accélèrent le diagnostic. Tous les contrôles de livraison sont réexécutés sur la pointe intégrée à livrer.

**Exemple.** Un agent modifie le type de l’heure de réservation pendant qu’un autre ajoute un filtre de calendrier. Les fichiers écrits diffèrent. Si le filtre a lu l'ancien type, sa preuve est obsolète. La modification d'un fichier d'aide sans dépendance de lecture peut être conservée.

**Pannes à injecter.** Terminer le processus avant l’envoi, après l’envoi, avant la promotion et après la promotion avant réponse. Rejouer chaque commande. Vérifier zéro double dépense, zéro écrasement et un reçu lisible pour chaque état. Le détail des transactions se trouve dans [Contrats et persistance](19_CONTRACTS_AND_STORAGE.md).

---

[← Fabrique des harnais](05_AGENT_FACTORY.md) · [Sommaire](README.md) · [Contexte et mémoire →](07_CONTEXT_AND_MEMORY.md)
