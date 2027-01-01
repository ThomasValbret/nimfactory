# 19 · Contrats et persistance

[Sommaire](README.md) · API, schémas, états, transactions et événements

## Frontière des échanges

Les conventions historiques restent utiles. Identifiants opaques, dates UTC ISO 8601, durées entières en ms, coûts en chaînes d’entiers micro-USD, JSON canonique [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785.html) et SHA-256. Refuser les clés dupliquées avant conversion en table, les champs inconnus et les schémas non pris en charge. La structure proposée `nf.command/1` appartient à cette architecture. Ne pas l’envoyer à l’ancien binaire.

Voir [les types Nim](annexes/contracts.nim), [le schéma du premier sous-ensemble](annexes/command.schema.json) et [ses vecteurs](annexes/commands.json). Le schéma couvre exactement `run.start` et `run.pause` pour F0. Le schéma contrôle la forme. Le décodeur doit encore refuser les doublons, les caractères de fin de ligne dans un identifiant et les montants hors domaine. Pour le stockage entier SQLite en V1, utiliser des montants de 0 à 9 223 372 036 854 775 807 micro-USD inclus. Un dépassement renvoie une erreur avant conversion. [Le modèle SQL réduit](annexes/admission.sql) ne couvre que la réservation et le rejeu sous concurrence. Chaque extension introduit un discriminant et ses vecteurs positifs et négatifs avant activation.

```json
{"schema":"nf.command/1","commandId":"c01","projectId":"p01","expectedVersion":4,"kind":"run.start","payload":{"prompt":"Convertis stdin en hexadécimal sans LF.","target":"linux-amd64","budgetMicroUsd":"0"}}
```

Le budget monétaire nul de cet exemple interdit toute dépense fournisseur. Les simulations restent possibles. L’identité de l’acteur provient de la connexion authentifiée. Un champ libre `actor` ne peut l’altérer. Le service construit lui-même l'empreinte sémantique du message accepté. Il exclut les données de transport et inclut le projet et la version attendue.

### Transport

Un processus d’entrée à commande imposée sur le serveur relaie les lignes JSON vers le socket Unix privé. Vérifier la clé d’hôte, la clé de l'opérateur, les droits sur le projet et le type de commande. Définir les canaux d'aperçu par autorisation spécifique. La session de commande ne fournit pas de shell générique. Voir les [paramètres du serveur SSH](https://man.openbsd.org/sshd_config.5).

CLI et pont écrivent une trame NDJSON UTF-8 par ligne sur stdout. Diagnostics humains sur stderr. Les artefacts sont référencés par identifiant et téléchargés par fragments sur un canal séparé. Les codes CLI proposés sont 0 succès de la commande, 2 entrée invalide, 3 mission refusée ou bloquée, 4 panne technique ou issue inconnue et 130 interruption. L'acceptation d'une commande n'est pas le verdict du projet.

### Catalogue de commandes à étendre

| Famille | Charge utile métier | Précondition et reçu |
|---|---|---|
| `project.create, project.import` | Nom et manifeste de base éventuel | Identité allouée par le service, inspection des exclusions, reçu de base |
| `run.start` | Prompt, cible, plafond | Projet accessible, reçu de mission et version d’intention |
| `run.answer, run.amend` | Identifiant du run, question ou version concernée, texte | Nouvelle intention et liste des travaux obsolètes |
| `run.pause, run.resume, run.cancel` | Identifiant du run | Transition durable, motif si une attente demeure |
| `file.save` | Chemin relatif, empreinte de base, contenu référencé | Pointe attendue intacte ou conflit et diff |
| `workflow.publish` | Empreinte du brouillon et version parent | Plan compilé ou diagnostics par nœud |
| `work.reassign` | Travail, nouveau profil et justification | Ancien bail neutralisé et nouvelle tentative autorisée |
| `preview.open, preview.close` | Candidat ou aperçu identifié | Capacité temporaire ou reçu de fermeture |
| `delivery.export, delivery.confirm` | Paquet, cible et preuve de réception selon l’action | État de transfert ou preuve locale |
| `snapshot, events.after, artifact.read` | Projet, curseur ou référence et plage | Lecture pure filtrée, sans admission de travail |

Les créations de projets ont une enveloppe du registre de projets distincte de celle d’un projet existant. Toute mutation exige une clé idempotente et une précondition de version. Une lecture ne peut déclencher une inférence. Exiger une transition de commande explicite pour régénérer un aperçu absent.

## État persistant minimal

| Relation logique | Clé ou contrainte | Responsabilité |
|---|---|---|
| `projects` | projectId, version | Pointe, politique, état d’archivage |
| `commands` | unique(projectId, commandId) | Acteur, empreinte et reçu immuable |
| `runs, intents, obligations` | runId et versions | Objectif, origine et critères |
| `plans, work_items` | runId, planVersion, workId | Graphe, entrées et dépendances |
| `attempts` | attemptId et epoch | Propriétaire, mandat, base et échéance |
| `effects` | effectId, unique(attemptId, ordinal) | Charge identifiée, rang et état d’envoi |
| `reservations, usage` | effectId et scope, unicité d’usage physique | Plafonds, réservations, règlement, correction attribuée |
| `artifacts, candidates` | Projet et empreinte | Références immuables et conservation |
| `checks, evidence` | checkVersion, subjectId, observationId | Attente, attribution et résultat |
| `releases` | releaseId et empreinte du paquet | Destination, vérification et export |
| `events` | unique(projectId, seq) | Flux ordonné, révision, type et référence |

Un seul fichier SQLite de contrôle en WAL local, clés étrangères activées, mode de synchronisation adapté à la durabilité exigée et un seul écrivain logique. Les gros octets sont matérialisés avant leur référencement en base. Les migrations sont numérotées, testées sur copie, accompagnées du manifeste de sauvegarde et d’une procédure de restauration. L’ancien RunStore n’est pas repris en écriture. Importer les projets par les sources et garder les anciens reçus en lecture seule.

## Transaction d'admission

```text
BEGIN IMMEDIATE
  vérifier droit courant pour l’acteur authentifié
  si commandId existe
    même acteur et même empreinte -> retourner le reçu enregistré
    sinon -> conflit d’idempotence
  vérifier expectedVersion, état, politique et identité des ressources
  calculer la transition sur l’état lu
  persister intentions, réservations nécessaires et transition
  incrémenter version, insérer événements et reçu
COMMIT
publier les notifications seulement après le commit
```

Terminer la transaction aussi sur rejeu ou refus, sans écriture métier additionnelle. En cas de `SQLITE_BUSY`, reprendre uniquement l’admission locale bornée avec la même identité. Une commande validée dont le reçu s'est perdu retrouve le reçu **avant** le contrôle de version. Une nouvelle intention sur une base périmée reçoit `stale_version` et la version courante.

### Effet physique et panne

`planned → reserved → dispatched → settled` est la voie normale d’une émission. La transition vers `dispatched` vérifie bail, version et droits en transaction avant l’appel externe. Une annulation prouvée avant émission libère la réservation. Après départ possible, passer à `unknown` si aucune observation fiable n'est disponible. Une réconciliation documentée règle l’effet ou atteste l’absence de débit. Le timeout seul n’autorise pas un renvoi. Une réponse arrivée après abandon alimente les comptes, jamais la pointe.

La destination Git ou le système de fichiers ne participe pas à la transaction SQLite. Enregistrer une intention de livraison avec ancienne et nouvelle empreintes. Appliquer par comparaison sur la destination. Si le serveur tombe, comparer son contenu aux deux valeurs. Nouvelle valeur → recontrôler puis sceller, ancienne → réappliquer uniquement si l’absence d’effet est établie, troisième valeur → conflit. Aucun succès déclaré dans la fenêtre intermédiaire.

## Machine d’état du run

| Origine | Événement et garde | Destination et effet |
|---|---|---|
| Aucun | Demande admise | `planning`, prise de base |
| `planning` | Ambiguïté qui interdit tout progrès | `waiting_input`, question persistée |
| `planning` | Plan validé avec travail prêt | `running` |
| `waiting_input` | Réponse valide | `planning`, nouvelle version |
| `running` | Front intégré | `verifying`, contrôles indépendants |
| `verifying` | Défaut réparable | `running` pour correction locale ou `planning` pour nouveau plan |
| `verifying` | Conditions préalables satisfaites | `delivering`, conditionnement et Q8 |
| `delivering` | Manifeste stable et preuves complètes | `done`, reçu de destination |
| `delivering` | Contrôle Q8 refusé | `running` pour réparation ou `blocked` avec cause |
| Mission active | Pause | `pausing` puis `paused` après arrêt des écritures |
| `paused` | Reprise et effets rapprochés | Retour au dernier état actif valide, sinon `planning` |
| Mission active | Amendement | Neutralisation des tâches invalidées puis `planning` |
| Mission active | Effet incertain empêchant le prochain progrès | `reconciling` puis retour à l’état admissible après rapprochement |
| Mission active | Impasse ou limite | `blocked` avec diagnostic et condition de reprise |
| `blocked` | Condition levée et commande de reprise | `planning` ou `reconciling` |
| Mission non terminale | Annulation | `cancelled` après arrêt des mutations. Les comptes restent rapprochables |
| `done` ou `cancelled` | Nouvelle demande | Nouveau run lié au précédent |

Lorsqu’une seule branche attend une réponse ou un rapprochement, le run reste actif tant que des travaux indépendants peuvent progresser. Toute autre transition est refusée. Le client lit `snapshot(project)` avec sa séquence, puis `events.after(seq)`. Ignorer un doublon de séquence. En cas de trou, demander les événements manquants ou un nouvel instantané. Le flux ne rejoue jamais une commande.

---

[← Serveur multiprojet](18_MULTIPROJECT.md) · [Sommaire](README.md) · [Qualification expérimentale →](20_BENCHMARKS.md)
