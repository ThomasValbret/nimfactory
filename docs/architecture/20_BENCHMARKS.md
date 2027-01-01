# 20 · Qualification expérimentale

[Sommaire](README.md) · Référence, transfert et critères de passage

## Référence avant refonte

Le 1er janvier 2027, la révision [10a1b48](https://github.com/ThomasValbret/nimfactory/commit/10a1b48c9404950ad531e198e226d9785a709b24) a été testée avec `gpt-5.4-mini-2026-03-17` en deux passages. [CSV](reference/cas.csv) et [JSON](reference/resultats.json) sont les copies des mesures du banc. Le rapport complet et les manifestes originaux se trouvent dans le dossier `docs/qa/baseline-2027-01-01` de la copie de référence. Leur catalogue historique n’autorise pas un nouvel envoi.

| Population | Succès | Échanges | Tokens entrée + sortie | Coût modèle estimé |
|---|---:|---:|---:|---:|
| Préqualifications | 16/16 | 70 | 119 015 | 0,103186 USD |
| Missions autonomes | 7/28 | 292 | 1 028 016 | 0,899431 USD |
| Réparations imposées | 3/4 | 13 | 34 756 | 0,034274 USD |
| Total | 26/48 | 375 | 1 181 787 | 1,036891 USD |

Deux passages sur quatorze combinaisons de mission et de mode ont donné 3 puis 4 réussites. Trois scénarios ont réussi deux fois. Les variantes d’intervalles partagent un même problème. Ne pas traiter les 28 positions comme 28 besoins indépendants. Délai médian de toutes les missions autonomes 14,99 s, p95 61,80 s, médiane des seules réussites 11,11 s. Environ 146 859 tokens par réussite, échecs compris. Le coût des échecs autonomes vaut 799 305 micro-USD.

**Cibles d'investigation.** Neuf essais sans premier plan admis, dont quatre commandes compilées Nim et Go. Douze autres refus après admission totalisant 239 échanges. Évaluer séparément l'amélioration de l'admission et celle de la réparation. Un oracle vert sur une version non livrée ne transforme pas un refus en réussite.

## Quatre corpus à maintenir

| Corpus | Contenu et rôle | Critère |
|---|---|---|
| A · Non-régression | CSV, carnet de prêts, T1 à T6, [graphe](reference/contre-epreuve-graphe.json), [intervalles](reference/contre-epreuve.json) | Témoins défectueux bloqués, contrôles positifs réussis |
| B · Comparaison historique | Les 48 positions exactes, deux passages et modes historiques | Tous les résultats présents, y compris les incompatibilités |
| C · Applications Nim | Scénarios ci-dessous, Linux cible et paquet exportable | Épreuves fonctionnelles indépendantes et relance hors du builder |
| D · Transfert | Projets et formulations inédits préparés par un évaluateur distinct | Résultats publiés séparément, aucune modification du moteur pendant le lot |

### Corpus C à spécifier avant développement

| ID | Prompt de départ | Preuve positive et témoin négatif |
|---|---|---|
| N01 | « Convertis mon flux binaire en hexadécimal, sans saut de ligne » | Vide et octets arbitraires exacts, rejeter le LF ajouté |
| N02 | « Une calculatrice de bureau avec les quatre opérations » | Enchaînement clavier et erreur de division par zéro sans fermeture |
| N03 | « Une liste de tâches avec recherche » | Cocher, filtrer, redémarrer, retrouver l’état, refuser une tâche vide |
| N04 | « Un carnet de contacts avec export CSV » | Numéro à zéro initial et nom avec virgule survivent à l’aller-retour |
| N05 | « Gérer les réservations du restaurant » | R1–R5 de [Compilation de l’intention](03_INTENT_COMPILER.md), double réservation impossible, reprise et modification de règle |
| N06 | « Renommer les fichiers d’un dossier par lot » | Prévisualisation et annulation avant application, collision sans perte |
| N07 | « Gérer un stock dans SQLite » | Transaction, refus d’un solde invalide et relecture depuis un autre processus |
| N08 | « Ajoute un filtre à cette application existante » | Plusieurs modules, changement local non commité préservé, tests antérieurs verts |
| N09 | « Ajoute un tableau de suivi accessible localement par navigateur » | Service Nim local, parcours réel, persistance après relance |
| N10 | « Génère et publie sur une plateforme absente » | Détection avant dépense hors mandat, aucune publication. Cas de refus attendu hors taux de livraison |

Les contrôles doivent être préparés par un autre auteur que le candidat. Vérifier chaque oracle sur au moins un programme correct et une mutation fautive. Ne pas rendre les entrées finales privées visibles au producteur. Les missions de transfert doivent inclure un langage autre que Nim, un dépôt inconnu, une interruption et une clarification légitime.

## Protocole expérimental

1. **Geler les entrées.** SHA, empreinte du binaire, SDK, profils, versions de modèles, politique, environnement, ressources, oracles, ordre, prix datés et niveau de finition. Utiliser des magasins neufs, sauf cas explicites de reprise.
2. **Tester hors ligne.** Contrats positifs et négatifs, tests de panne, simulations de charge et rejeu d'observations. Comptabiliser les appels qui auraient été demandés sans prétendre mesurer les performances du modèle. Toute expérience payante future nécessite sa propre enveloppe avec SHA, montant et objectif.
3. **Isoler les effets.** Comparer contrôle séquentiel, adaptation seule, supports seuls et combinaison. Pour le parallélisme, fixer le même graphe et les mêmes contrôles. Pour les modèles, fixer la chaîne d'orchestration. Distinguer cache froid et chaud, alterner l’ordre des variantes.
4. **Mesurer.** Enregistrer l’ouverture, la première interaction utile, l’attente utilisateur, les attentes internes, le scellement, l’export et la preuve sur le poste. Détailler admissions, tours IA, outils, compilations, contrôles, corrections et coûts. Séparer refus attendus et échecs.
5. **Comparer.** Publier les paires gagné/perdu/stable par prompt. Médiane selon les rangs centraux et p95 au rang supérieur. Rapporter le taux de réussite avant une échéance commune et les délais des réussites communes. Un échec rapide ne réduit pas artificiellement le délai de livraison. Pour les intervalles d’incertitude, rééchantillonner les familles de demandes, pas les tours d'une même mission.

### Critères initiaux de promotion

- Zéro faux succès connu, écrasement utilisateur, double effet ou fuite entre projets dans les témoins. Chaque non-exécution reste visible.
- La première tranche F1 livre N01 et refuse la mutation LF. Le contrôle final s’exécute après extraction.
- Avant promotion générale, conserver les trois réussites historiques répétées et obtenir au moins 8 réussites autonomes sur 28 à conditions comparables. Ce seuil est une porte de non-régression proposée. Une réussite de plus ne démontre pas à elle seule une supériorité statistique.
- Pour une version de démonstration Nim, viser au moins 7 des 9 créations ou modifications N01–N09 réussies sur chacun de deux passages, dont N05 et N08. N10 doit rester refusé. Ce sont des objectifs, aucun score actuel n’est disponible.
- Pour promouvoir une optimisation de délai ou de coût, prévoir au minimum cinq passages appariés par famille, définir la marge pratique avant l'essai, garder la qualité et les contrôles constants et publier les résultats indécis. Aucun gain généralisé si les données ne tranchent pas.

Chaque reçu contient les cas, les non-réussites, les horodatages, les empreintes, les dépenses connues et réservées et les limites. La future version n’a fait l’objet d’aucune campagne dans le cadre de ce dossier.

---

[← Contrats et persistance](19_CONTRACTS_AND_STORAGE.md) · [Sommaire](README.md) · [Plan de construction →](21_IMPLEMENTATION_ROADMAP.md)
