# Du prompt au reçu · deux passages guidés

[Sommaire](../README.md) · [Contrats du service](../19_CONTRACTS_AND_STORAGE.md)

## Cas N01 · une commande exacte

Le prompt de ce témoin est « Lis les octets de stdin et écris leur hexadécimal en minuscules sans séparateur ni saut de ligne. N’ajoute rien sur stderr. » La cible est Linux amd64. Le mode de fournisseur est simulé. Le plafond de dépense est nul. Le service possède déjà une base vide de projet et l’autorisation d’exécuter un candidat confiné.

| Séquence logique | Commande, observation ou décision | Donnée durable et suite |
|---:|---|---|
| 1 | Le client envoie `run.start` avec clé c01 | Un reçu pointe vers r01 et un instantané de la demande |
| 2 | Extraction du format, du flux et de la négation | O1 octets arbitraires, O2 hexadécimal minuscule exact, O3 aucune sortie secondaire |
| 3 | C=0,10 selon la grille H01 du profil simple | Mode direct, profil `nim.cli.stream`, un travail autorisé |
| 4 | Déclaration de Q0, Q1, Q2, Q5 et Q8 | Les attentes privées sont liées au contrat, aucune ligne shell ne vient du modèle |
| 5 | Le fournisseur simulé remet un candidat | Le compilateur produit B1, la vérification teste B1 et observe un LF |
| 6 | L’oracle envoie l’observation sur la sortie attendue | Ne pas qualifier. Conserver B1 pour analyse |
| 7 | Diagnostic de différence d’octets, contrôle conforme au prompt | Le réparateur reçoit la différence et la portée, sans accès à l’oracle |
| 8 | La seconde proposition retire le LF | B2 est compilé et les cas publics et privés sont rejoués |
| 9 | Création du paquet P2 et extraction en destination propre | Le programme relancé sans connexion au builder respecte toutes les attentes |
| 10 | Transaction de clôture | La version, les preuves et la destination sont liées au reçu de r01 |
| 11 | Le client perd la connexion et répète c01 | Retour du reçu initial, puis lecture de l’état courant de r01, aucun appel supplémentaire |
| 12 | L’utilisateur exporte P2 | Vérification locale de l’empreinte, puis lancement à sa demande |

Les séquences sont illustratives. Une vraie exécution ajoute notamment les événements de réservation et d’admission. Le [témoin Nim](n01.nim) fournit une implémentation correcte et une mutation contrôlée pour éprouver l’oracle. Le binaire de production ne connaît ni le nom N01 ni le drapeau de mutation.

### Contrat de dialogue avec le modèle

| Profil | Informations indispensables | Réponse attendue | Rejet |
|---|---|---|---|
| Analyste | Prompt exact, origine des exemples, portée autorisée | Liste de clauses avec références et questions | Ajout non justifié de contraintes |
| Planificateur | Obligations, profils disponibles et ports | Sous-graphe ou diagnostic explicite | Programme d’exécution arbitraire ou contrôle contradictoire |
| Développeur | Mandat, interface, préimage, opérations disponibles | Référence du candidat ou blocage | Écriture hors mandat |
| Réviseur | Diff, comportement attendu, observations ciblées | Constat reproductible et gravité | Approbation sans preuve utilisée pour clôturer |
| Réparateur | Candidat, observation, hypothèse et contrôles à préserver | Delta limité, résultat attendu et limites | Répétition sans observation nouvelle |

Exemple de consigne de réparation à rendre depuis le contrat plutôt que depuis le nom du cas.

> La sortie contient un octet 0x0A supplémentaire après la représentation hexadécimale. L’exigence O2 impose une égalité octet par octet. Corrige seulement la production du flux dans le périmètre accordé. Conserve le traitement des octets non textuels. Signale tout conflit avec l’interface et remets une version vérifiable.

## Cas métier · arbitrage pendant la production

Le restaurant adopte des créneaux de 90 minutes par table. Le service construit un contrat de données commun. Les travaux B, C et D du [graphe de planification](../04_PLANNING_ENGINE.md) partent d'une base commune. Le formulaire de D fonctionne déjà sur des doublures de données. Le Studio indique « aperçu sur données simulées ». Le calendrier est utile pour discuter l’ergonomie, sa persistance n’est pas encore prouvée.

L’utilisateur demande un indicateur de places libres. L’analyste constate deux interprétations : les tables disponibles ou la somme des couverts disponibles. Dans ce scénario l’utilisateur choisit les tables. R5 est ajouté sans modifier R2. Un travail de lecture produit la liste des tables libres. La nouvelle vue attend cette sortie et le service réel. Les travaux indépendants de persistance continuent. L'ancien écran peut être conservé pour comparaison.

### Décomposition vérifiable de R2

- Le port de disponibilité reçoit un identifiant de table et deux bornes ordonnées. Un intervalle vide ou inversé est rejeté avant écriture.
- Deux intervalles actifs de la même table se chevauchent si `débutA < finB et débutB < finA`. L'égalité d'une fin et d'un début laisse une place.
- Le stockage reprend ce test à l’intérieur de la transaction d’écriture. Deux fenêtres peuvent afficher le même créneau disponible avant que l'une valide.
- Une erreur de concurrence doit laisser la seconde saisie modifiable avec un message explicite. Une seule nouvelle réservation peut être relue.
- L’oracle vérifie la règle dans la fenêtre et dans une base d’essai indépendante du jeu de données utilisateur.

### Calcul d’une intégration illustrée

Après A, B prend 30 s, C 20 s et D 25 s. E attend B et C puis prend 10 s. F attend D et E et prend 8 s. Avec trois places, F termine au plus tôt à 48 s hors coordination. En série, le total est 93 s. Avec 7 s de coordination et 10 % de risque de reprise de 20 s, le gain attendu tombe à 36 s. Ce calcul compare des durées hypothétiques à partir de la fin de A. Il ne chiffre pas un gain mesuré.

### Critère de revue de ce parcours

Un agent d’implémentation doit pouvoir indiquer la version qui porte la demande, le lieu où vit la règle métier, le travail qui possède la mutation, le contrôle qui observe la persistance, le coût d’une nouvelle tentative et le dernier candidat récupérable. Une de ces réponses absente signale une lacune du contrat à résoudre avant d’élargir la charge.
