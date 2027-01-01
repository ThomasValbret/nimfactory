# 02 · Moteur et poste Linux

[Sommaire](README.md) · Processus, modules, flux et isolement

## Topologie retenue

`nfd` est un processus Nim par serveur. Il possède l’autorité transactionnelle et un ordonnanceur logique. `nf` et `nf-studio` sont deux clients du même service. Le pont SSH transmet des trames au socket Unix du service. Un exécuteur éphémère ne possède ni connexion SQLite de contrôle ni clé fournisseur.

```mermaid
flowchart TB
  UI["Poste · Studio GTK4 ou CLI"] -->|SSH| Bridge["Pont de commandes"]
  Bridge --> Service["nfd · identité et commandes"]
  Service --> Core["Intention, plan et décision pure"]
  Core --> Tx["Transaction état, budget, effets"]
  Tx --> DB[("SQLite local")]
  DB --> Queue["Effets persistés admissibles"]
  Queue --> Agent["Harnais SDK et BrokerPort"]
  Queue --> Worker["Processus isolés"]
  Agent --> Worker
  Worker --> Files["Arbres et artefacts"]
  Worker --> Obs["Observations attribuées"]
  Agent --> Obs
  Obs --> Service
  DB --> View["Projections par projet"]
  View --> UI
```

### Unités de compilation

| Module cible | Dépendances autorisées | Responsabilité unique |
|---|---|---|
| `contracts` | Bibliothèque standard pure | Types, validations, identités et interfaces de ports |
| `intent, planning, execution, quality` | `contracts` et fonctions standard pures | Décisions sans horloge, réseau, accès fichier ni SDK |
| `application` | Contrats et fonctions métier | Composer admission, évolution et projection |
| `runtime` | Contrats, application | Boucle d'événements, files, échéances et retour des observations |
| `adapters` | Contrats et bibliothèques nécessaires | SQLite, Git, processus, SDK, graphe, transport et outils |
| `studio, cli` | Contrats de transport et vues | Intention d'interface, rendus et reprise du curseur |
| `bootstrap` | Toutes les fabriques | Instancier les adaptateurs et injecter les ports une fois |

Vérifier ces imports en CI, y compris les fichiers inclus. Le domaine ne dépend pas d’un module d’adaptation via un alias. Un pilote peut compiler la décision avec uniquement les contrats et des données simulées.

### Une décision reproductible

```text
decide(snapshot, input, policy, observedClock) -> Transition
  si commande déjà vue, retourner le reçu ou le conflit
  vérifier version, acteur et nature de l’entrée
  traiter contrôle utilisateur, rapprochement ou observation
  dériver obligations ouvertes et effets compatibles
  choisir le travail admissible ou le motif d’attente
  produire nouvel état, demandes d’effets et événements ordonnés
```

Les entrées incluent explicitement temps, versions, capacités et coûts connus. La sélection conserve un ordre total même à scores égaux. Une réponse antérieure d’un modèle peut être rejouée comme observation. Un modèle sollicité à nouveau peut répondre différemment. Cette distinction délimite la promesse de déterminisme.

## Concurrence et propriété mémoire

- Boucle `std/asyncdispatch` pour le transport et les attentes du coordinateur. Aucune attente bloquante de compilation ou de modèle sur le chemin d'une commande de pause. Les E/S synchrones potentiellement longues s’exécutent dans un processus auxiliaire.
- Un écrivain SQLite dédié reçoit des messages copiés, identifiés et bornés. Les transactions sont courtes. Le résultat d'un processus ne devient visible qu'après validation de sa version. Les lectures de Studio passent par des projections. Le fichier SQLite reste sur le disque local du serveur.
- Les objets mutables du SDK restent dans leur propriétaire. Les traitements auxiliaires échangent des octets ou des références d’artefacts immuables. Évaluer ORC avec les cycles de callbacks, mesurer le pic mémoire et libérer les références à la fin de chaque tentative.
- Limites initiales de laboratoire par connexion, 128 notifications en attente et 1 Mio par trame. Coalescer la progression, conserver le curseur des événements persistants. Lors d’une saturation, répondre `resync_required`. Réserver une voie courte aux commandes pause, annulation et rapprochement.
- Un groupe de processus par exécution externe. L'agent d'exécution fixe durée, mémoire, nombre de processus et taille des sorties. Une fin par signal laisse une observation, jamais une réussite implicite.

La simplicité d’un seul processus est adaptée au contrôle local. La séparation des compilateurs isole les plantages et permet l'annulation des enfants. Des threads partageant des sessions SDK imposeraient une validation supplémentaire de la propriété mémoire. Des microservices distribués demanderaient un protocole de cohérence supplémentaire sans besoin démontré en V1.

## Cas de panne architectural

Studio demande une pause pendant un compilateur lent. La commande persiste `pausing` puis le moteur cesse d'admettre de nouvelles mutations. Les processus annulables reçoivent un signal, les émissions distantes déjà parties restent comptabilisées. Le coordinateur enregistre le dernier candidat complet, attend l'arrêt des écritures puis passe à `paused` ou `reconciling` en cas d'incertitude. Une reconnexion récupère la version correspondante. Un retour tardif peut régler un coût sans modifier ce candidat.

**Test de frontière.** Un compilateur simulé attend 30 secondes. Une seconde mission reçoit une commande de lecture pendant ce délai. La pause de la première doit être persistée avant la fin du compilateur. Tuer puis relancer `nfd` à cette frontière et contrôler le nombre d'effets.

Références de conception · [Nim ORC](https://nim-lang.org/docs/mm.html), [asyncdispatch](https://nim-lang.org/docs/asyncdispatch.html), [transactions SQLite](https://www.sqlite.org/lang_transaction.html), [WAL sur stockage local](https://www.sqlite.org/wal.html). Voir [Contrats et persistance](19_CONTRACTS_AND_STORAGE.md) pour les invariants de version.

---

[← Du besoin au produit](01_PRODUCT_VISION.md) · [Sommaire](README.md) · [Compilation de l’intention →](03_INTENT_COMPILER.md)
