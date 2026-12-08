# P2.1f.4b.2 — Résultats métier et contexte

Base 0e2e1353f098a4087244b71377363b369ea1673f, #66 fusionnée, main CI 48133409623 verte (12/12), PROFILE_CAMPAIGN_OK 8/23. SDK et catalogue inchangés.

## Résultat métier

Pour les routes plan/revise profilées, le parser accepte un seul objet JSON strict ou une unique fence JSON : clés dupliquées, objets concaténés et prose extérieure ne sont plus acceptés. Les chemins historiques non profilés gardent extraction historique, mais parseJsonStrict refuse les doublons. Le validateur de DAG existant refuse les étapes sans titre ni objectif, champs structurants de type incorrect, critères non textuels et but blanc. Les propositions canoniques réutilisent le codec RevisionProposal/0.2 ; la normalisation refuse toute modification/suppression d'un id absent, ajout d'un id existant, opérations conflictuelles et invalidations de preuve inconnues. Le delta part du plan courant, ne crée pas implicitement une étape. Les formats hybrid/full plan sont conservés.

Le rapport plan_result_admission/1.0 porte la version du profil, empreinte, tentative effectivement consommée (incluant recovery), SHA-256 du résultat et du plan normalisé, format, stade parse/domain/progress rejeté ou published. Published seulement après commit ; pas un verdict done ni homologation. Le schema cible du profil reste une référence ; pas de prétention à un codec universel de tous les résultats legacy. Réutilisation du RunStore, du BrokerPort et des parseurs existants.

Qualification : nouveau binaire test_plan_profile_results, parcours ask/revise réel sur HTTP loopback + SQLite, trois plans invalides refusés sans plan, plan publié, delta modifiant étape absente refusé, delta valide appliqué et relu dans le store, six appels observés. Témoin obligatoire indépendant dans le runner. Fixtures historiques conservées.

## Contexte

La garde avant réservation du chemin natif compte l'estimation des messages effectivement destinés au BrokerPort (contenus, rôles, ids, arguments de tool calls et schéma des outils), avec la heuristique existante 4 octets/token + framing. Refuse avant réserve/envoi si supérieur à l'enveloppe d'entrée effective. Aucun nouveau tokenizer ni troncature des fragments obligatoires. Le reçu indique méthode, maximum estimé tenté et nombre de refus. Le SDK reste maître de la préparation ; si le SDK refuse avant la frontière, la preuve est seulement l'absence d'envoi. Les cinq témoins natifs vérifient le pic estimé des requêtes réellement observées ; contre-épreuve à budget d'entrée 1, aucun appel ni réservation, arguments/schéma inclus dans estimation. Pas de garantie d'exactitude du tokenizer fournisseur ni du nombre réel de tokens. Le direct conserve son contrôle existant.

## Reste

Le résultat cible formel de tous les formats legacy et leurs variantes, tokenizer exact, plafond monétaire d'instance spécialiste, crash/effet déjà lancé, options et fournisseurs réels restent non qualifiés. Pas de promotion universelle. Pas de compilation locale Nim ; nouvelle CI et revue indépendante P8 nécessaires avant épinglage. Pas de dépense réelle, aucune fusion par l'agent.

Complément : le reçu distingue empreinte du plan normalisé et empreinte du PlanVersion réellement persisté ; les témoins relisent les deux versions et recalculent cette dernière. Les champs de résultat proposés par un modèle sont purgés à la matérialisation des étapes, qui restent pending ; seul le mécanisme existant de conservation sélective peut réattacher les preuves historiques. Test négatif de faux résultat verify.ok fourni dans le plan.
