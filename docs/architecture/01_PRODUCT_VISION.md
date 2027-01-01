# 01 · Du besoin au produit

[Sommaire](README.md) · Contrat utilisateur, parcours et niveaux de finition

## Un prompt de référence

> Fais-moi une application pour gérer les réservations de mon restaurant.

La réponse initiale proposée à l'écran est courte.

> Je prépare une application Linux avec un calendrier, une fiche de réservation et un fichier de données local. Vous pourrez essayer la création et l’annulation avant la livraison. Je pars sur un seul poste de gestion. Comment attribuez-vous les places, par table ou selon un nombre total de couverts ?

Cette question change le modèle de données et la validité d’une réservation. Pendant l'attente, le moteur vérifie l'environnement, prépare la navigation et construit un exemple isolé. Il conserve l'attribution des ressources comme décision ouverte. Il ne présente pas une réservation simulée comme fonctionnalité terminée.

Dans le scénario de qualification, la réponse est « Par table, une heure trente, et je veux garder le numéro de téléphone s’il est fourni ». La règle d’occupation devient explicite. L’agent propose une vue jour, un formulaire, une action d’annulation et une liste par table. Il ne crée ni compte en ligne ni envoi de SMS. Les données de démonstration sont fictives.

| Moment | Expérience visible | Condition mesurable |
|---|---|---|
| Admission | Carte de demande avec intention, hypothèses et projet | L'identité de la commande et la portée sont persistées avant le premier effet |
| Premier résultat utile | Choisir le jour, saisir une réservation, la retrouver | Interaction réelle sur le candidat, état « aperçu », identifiant visible |
| Retour | « Montre aussi les créneaux libres » | Retour rattaché à la version et à la vue. Les travaux indépendants continuent |
| Livraison | Installer le paquet, ouvrir, fermer, rouvrir | Une réservation persiste sur le poste cible, aucune dépendance au serveur de construction |
| Évolution | Revenir sur le projet depuis un autre poste | L’état serveur et les reçus reparaissent. Les données réelles de l’application restent locales |

## Trois niveaux de finition observables

- **Essai.** Demandé comme prototype. Parcours principal exécutable, limitations affichées, données d'essai isolées. Les contrôles obligatoires du prototype restent requis. Ce niveau ne satisfait pas une demande d’application quotidienne.
- **Usage quotidien.** Valeur par défaut pour « fais-moi une application ». Persistance si les données survivent à la session, validation des saisies, états vide et erreur, navigation clavier, documentation de lancement, export et restauration des données selon le besoin.
- **Exploitation renforcée.** Demande explicite de partage, de migration sensible ou de continuité. Ajouter critères d’accès, reprise, capacité et recette de migration. Signaler les capacités hors périmètre avant d'engager des travaux qui en dépendent.

Le niveau décrit la qualité attendue. Un petit utilitaire peut avoir une exigence d’exactitude élevée. Le nombre de pages ou de mots du prompt ne suffit pas à déduire la profondeur de travail.

## Variations à tracer de bout en bout

| Demande | Choix initial | Preuve minimale | Décision en cas d’impossibilité |
|---|---|---|---|
| « Convertis stdin en hexadécimal, sans retour ligne » | CLI Nim, action directe | Octets vides, non UTF-8 et absence de LF | Signaler une chaîne de compilation indisponible |
| « Ajoute un export au carnet de prêts » | Identifier pile, tests et modifications existantes avant d'écrire | Export relu par un autre lecteur, prêts et modifications antérieures préservés | Proposer un patch si la base a changé |
| « Ajoute une page web de suivi » | Serveur Nim local avec HTML, SQL si nécessaire | Requête navigateur, mutation puis relecture après redémarrage | Profil web incomplet visible, aucun faux succès |
| « Publie-la sur les magasins mobiles » | Capacité absente du premier produit | Aucune action externe | Expliquer la limite, conserver la demande et demander un objectif alternatif |

## Répartition des décisions

Le moteur choisit les conventions internes et les outils déjà agréés. L’utilisateur tranche les règles métier incompatibles, l’usage de données réelles, les dépenses hors enveloppe et les effets externes. Le bouton « automatique » délègue les décisions réversibles dans le mandat courant. La fermeture du client ne retire ni n’accorde de droits.

Un utilisateur avancé peut consulter les obligations, figer un contrat, désactiver une recommandation facultative ou proposer un autre plan. Seule une commande d’amendement peut modifier l’objectif. Le changement est visible avant le travail suivant. Le moteur expose séparément ce qui fonctionne déjà, ce qui reste à prouver, la cause d’une attente et le coût engagé.

**Vecteur produit.** Rejouer le même prompt en mode guidé et automatique, avec la même réponse sur les tables. Les deux parcours doivent produire la même liste d’obligations métier et les mêmes refus sur les chevauchements. Une confirmation prévue par la politique est comptée à part de l’aide nécessaire pour débloquer le code.

---

[← Décisions fondatrices](00_MASTER_DOCUMENT.md) · [Sommaire](README.md) · [Moteur et poste Linux →](02_SYSTEM_ARCHITECTURE.md)
