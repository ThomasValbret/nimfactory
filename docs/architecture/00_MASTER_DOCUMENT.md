# 00 · Décisions fondatrices

[Sommaire](README.md) · Portée, responsabilités, alternatives et critères de révision

**Statut · spécification proposée 0.1 · 1er janvier 2027.** Ce dossier décrit le produit à construire. Les seules performances observées proviennent du [banc historique](reference/cas.csv). Les chiffres de réglage sont des hypothèses à invalider. Les signatures Nim illustrent la frontière des modules. Les exemples de données ont des identifiants fictifs.

## Décision de conception

Un serveur Linux conserve les projets et orchestre des opérations courtes et vérifiables. Un utilisateur peut dicter un objectif, fermer Studio, revenir après une coupure, modifier une fonction et récupérer un programme. La même mission traverse toutes ces interactions. Le moteur produit d’abord du Nim pour Linux x86-64. Il sait préserver une pile existante et accepter d’autres familles via les profils.

Le centre du système est une **liste d’obligations versionnées et de preuves manquantes**. Le plan est une façon de satisfaire ces obligations. Une étape peut être remplacée, une exigence ne peut disparaître qu’à la suite d’un amendement traçable. Chaque tour choisit la prochaine opération qui apporte une preuve ou réduit une incertitude. Les modèles proposent, les exécuteurs observent, le moteur décide.

| Ordre | Critère d’arbitrage | Exclusion immédiate |
|---|---|---|
| 1 | Fidélité à la demande, préservation des données et permissions | Obligation perdue, essai non exécuté déclaré vert, mutation hors mandat |
| 2 | Part des demandes livrées correctement sans aide imprévue | Livraisons erronées, dégradation de la qualité exigée |
| 3 | Délai du premier usage, puis de la livraison vérifiée | Amélioration due au retrait des tâches difficiles |
| 4 | Coût complet par application réussie | Dépenses inconnues ramenées à zéro ou oubli des échecs |

L’objectif « moins cher » reste à démontrer. L'unité commerciale utile est une demande aboutie sur la cible attendue. Un même projet peut avoir plusieurs demandes. Les corrections internes et réexports d’une demande ne créent pas de succès supplémentaires.

## Trois conceptions confrontées aux mêmes événements

| Épreuve | Boucle unique avec outils | Pipeline fixe par rôles | Moteur adaptatif retenu |
|---|---|---|---|
| Petite commande qui inverse deux nombres | Un tour et un contrôle suffisent | Le plan et la revue générale retardent le résultat | Chemin direct compilé en un travail et un contrôle |
| Test faux exigeant un retour 1 sur un cas valide | L’agent peut satisfaire le test en cassant le produit | Un validateur tardif rejette tout le lot | Le conflit entre l’exemple et le test gèle ce test avant réparation |
| Modification d’une interface pendant la production | Nouvelle conversation ou contexte devenu ambigu | Reprise au début de la phase | Révision du contrat et invalidation des seuls consommateurs concernés |
| Coupure après envoi au modèle | L’historique seul ne tranche pas l’envoi | Rejouer la phase risque une seconde dépense | Effet réservé, issue inconnue persistée et rapprochement ciblé |
| Coût de construction du moteur | Faible | Modéré | Plus élevé, surtout pour les identités et l’invalidation |

Ces conclusions sont des hypothèses de conception. Pour les éprouver, faire jouer les trois politiques sur les mêmes observations enregistrées, avec les mêmes interdictions et contrôles finaux. Mesurer les tours de pure coordination et le nombre d’invalidations inutiles. Si la boucle simple égale la solution adaptative en qualité, coût et délai sur une classe, activer la boucle simple pour cette classe derrière le contrat commun. Le défaut principal de la proposition est la complexité de son propre compilateur. F1 doit prouver qu’une commande simple fonctionne sans modèle de planification.

## Conserver, reconstruire ou écarter

| Héritage | Décision | Coût principal | Épreuve avant réemploi |
|---|---|---|---|
| Contrats, cas de commande, reçus de livraison | Reprendre les invariants et les vecteurs dans de nouveaux types | Traduction et comparaison de schémas | LF obligatoire, mode exécutable et port de données exacts |
| Registre fichier | Conserver les règles de réservation, déplacer l’écriture en transaction | Import des usages pour comparaison en lecture seule | Deux prétendants pour une seule place |
| Coordination dans le grand pipeline | Réécrire en décisions pures | Expliciter les effets et l’ordre de reprise | Rejeu sans émission ni double application |
| Studio navigateur | Conserver les scénarios, reconstruire les vues natives | GTK, accessibilité et reconnexion | Parcours complet à la souris puis au clavier |
| SDK et graphe | Adapter une capacité à la fois | Qualification sur révision précise | Un seul appel physique par autorisation, aucun double ordonnanceur |

L’[audit de la version précédente](../qa/AUDIT_ARCHITECTURE_NIMFACTORY_2027-01-01.md) décrit un remplacement progressif dans le dépôt existant. Le présent mandat ouvre une branche indépendante. L’ancien document de travail reste normatif pour interpréter l’existant. Les changements de surface, de persistance et de découpage sont des décisions propres à cette branche. Les règles de preuve, de budget et d’autorité restent applicables.

## Limites du premier produit

Un utilisateur de confiance, plusieurs projets, plusieurs postes successifs, serveur unique et stockage local. Les programmes générés et les dépôts importés sont traités comme non fiables. Les secrets du serveur, la publication publique, le paiement et la gestion SaaS restent hors du livrable de base. L’application exportée doit pouvoir démarrer sans service NimFactory. Une demande explicite de service externe déclenche une décision de capacité et de droit.

**Décision suivante.** Construire le scénario CLI de [Plan de construction](21_IMPLEMENTATION_ROADMAP.md). L’évaluation indépendante de la version produite précède toute montée en parallélisme. Le masque des fonctions activées permet de revenir à une voie séquentielle sans perdre les reçus.

---

[Sommaire](README.md) · [Du besoin au produit →](01_PRODUCT_VISION.md)
