# NimFactory — Document de travail : reprise du chantier sur un nouveau serveur

Version 0.2 — 28 novembre 2026. Destinataire : codeurs embauchés sans connaissance du dossier, disposant d'un accès Git et d'un serveur vierge. Ce document est la source de travail ; les documents antérieurs (contrats v0.1, carnets, PR) sont des ressources consultables, pas des plans à suivre.

### Complément du 23 décembre 2026 — catalogue fournisseurs

La configuration des fournisseurs distingue identité de facturation, endpoint
et protocole. Le contrat pur `nimfactory.provider-catalog/0.1` porte les modèles
observés, les tarifs entiers en micro-USD par million de tokens, leurs sources et
leur expiration. Les lectures HTTP restent dans un adaptateur, les inférences
dans `BrokerPort`, et les réservations dans le `BudgetLedger` existant.
La CLI et Studio partagent la projection de ce catalogue. Un prix absent,
périmé ou appartenant à un autre endpoint n'est pas zéro ; une estimation n'est
ni une facture ni la preuve d'un plafond dur. Le mécanisme et ses limites sont
décrits dans [PROVIDERS.md](PROVIDERS.md). Ce complément n'ajoute aucune
dépendance et ne modifie aucun pin amont.

### Complément du 24 décembre 2026 — campagnes natives, lot 1b

Le contrat pur `nimfactory.campaign/0.1` sélectionne des cibles dans le registre
commun des fournisseurs et décrit des missions avec oracle externe. Le
contrôleur Nim passe par les commandes du moteur, son `BrokerPort`, un seul
`BudgetLedger` partagé et le `RunStore` existant. La préqualification concerne
la configuration exacte et le mode d'agent exercé ; elle ne vaut pas
homologation générale d'un fournisseur. L'état interrompu ou d'issue inconnue
reste bloquant sans réémission automatique. L'identité compilée, les entrées
figées et les preuves finales sont vérifiées avant qualification.

Le lot qualifie l'arbre candidat accepté ; il ne revendique pas la livraison
vers une destination ni l'autonomie généraliste à partir des seuls témoins
hors ligne. Les campagnes restent sérialisées sous verrou POSIX. Aucun pin ni
aucune dépendance ne change. Le guide actif est [CAMPAIGNS.md](CAMPAIGNS.md) ;
le runner Python M12 conserve uniquement son rôle historique de régression.

### Complément du 28 décembre 2026 — séries de campagne

La politique historique continue de bloquer la campagne entière à la première
issue inconnue. Un manifeste qui affecte explicitement des sous-plafonds
`budget.series` peut isoler la série touchée par une panne fournisseur attestée.
La tentative et la série restent bloquées, la réservation reste ouverte et
le bilan global reste `unknown`. Seules les séries indépendantes déjà admises
peuvent continuer pendant la même exécution. Le [contrat des campagnes](CAMPAIGNS.md#isoler-les-séries)
décrit cette extension, sans deuxième registre, nouveau fournisseur ni nouvelle dépendance.

## 1. Objet et destination

NimFactory est un produit unique à deux surfaces, posé sur un même moteur :

- Surface B (builder). Depuis une demande en langage naturel, conduire un projet jusqu'au livrable exécutable : plan, agents, implémentation, vérification, révision, livraison. Multi-langage pour les projets produits. Autonomie d'enchaînement maximale compatible avec des critères d'acceptation vérifiés.
- Surface I (IDE agentique). Pour les travaux profonds, évolutifs, pas à pas : contrôle de workflow complet (pause, révision de plan, réaffectation, reprise, comparaison de candidats), avec visibilité temps réel sur l'état, les preuves, les décisions et les coûts.

Contrainte transverse : économie maximale de tokens. Elle est architecturale (préparation déterministe du contexte, sélection ciblée, cache, petits modèles bornés), pas incantatoire. Elle se prouve par mesure.

Principes posés par le propriétaire :

- NimFactory est auto-suffisant. Les dépôts tiers (NimAgentLibrary, nimgraph) sont des briques à consommer dans leur état actuel, à épingler par SHA. Les demandes d'extension qui leur ont été adressées ne sont pas certaines d'aboutir : aucune phase ci-dessous n'en dépend.
- Le builder d'agents est un composant de NimFactory. C'est NimFactory qui compose, équipe et cadence ses agents (rôle, modèle, outils, mandat, budget, contexte), à partir des primitives existantes du SDK, sans attendre que le SDK fournisse cette couche.
- Les projets tiers n'ont pas vocation à nourrir NimFactory. Toute capacité manquante est portée par un module NimFactory derrière un port ; un adaptateur la raccorde à une brique tierce si elle existe et se qualifie.

## 2. État de départ

Dépôts et pointes de référence (28 novembre 2026) :

- `ThomasValbret/nimfactory`, main `72dbd5b`. Moteur de pilotage `project run`, Studio (serveur + client navigateur embarqué), contrats F0–F17, journal durable, ledger, exécuteur M1. Pin actuel : `nimagent >= 0.2.0` @ `bf22665` (chemin local). Licence courante : Apache-2.0 ; bascule vers la licence non libre de NimAgentLibrary demandée (section 10.1).
- `ThomasValbret/NimAgentLibrary`, main `4ff0a71` (PR #38–#44 fusionnées le 28 ; #45, #46 ouvertes ; #36 à vérifier). SDK v0.2.0 : construction explicite d'agents, chaîne de sécurité au dispatch, outils workspace durcis, mémoire durable, délégation bornée, client MCP, sorties structurées, streaming.
- `ThomasValbret/nimgraph`, main `436d079`. Cadre de graphes v1 (produit le 28 par agents, non requalifié indépendamment) : noyau déterministe (ids, delta, state, graph, validate, runtime, trace, checkpoint), canaux, rôles JSON, motifs, CLI, tests hors ligne.

Ce qui est démontré par les campagnes réelles : enchaînement plan → étape → appel fournisseur → application de diff → vérification → reçu, avec persistance du blocage et comptage par rôle (campagnes de l'ordre de 0,002 USD) ; parcours CSV livré jusqu'au binaire ; carnet de prêts Python/SQLite via Studio.

Ce qui est démenti par les contre-épreuves indépendantes (les trois témoins défectueux, à rejouer en phase 0) :

- T1 : une route mentionnée en commentaire satisfait le vérificateur (`verify.nim` L281 à `aad1a9b`).
- T2 : une réponse HTTP 200 sans effet en base compte comme restitution.
- T3 : une mission bloquée par dépendance absente passe done à la relance sans livrer d'arbre.

Défauts de concurrence constatés : deux `project step` concurrents sur la même étape atteignent tous deux le fournisseur (attribution non atomique, PR #5) ; révisions CLI/Studio concurrentes s'écrasant ; révisions identiques répétées épuisant le run sans progrès.

Défauts de la vague A relevés à la requalification (SHA `1e82500`) : validations F0 trop permissives ; identités de snapshots F1 incorrectes ; commit de transition F3 acceptant un ancien epoch ; F4 acceptant ports requis non raccordés et cycle parasite ; F14 autorisant valeurs négatives et réservations incohérentes.

Spécialisation câblée : `plan_context.nim` à `0bceba8` (une étape par fichier, un `target_file` par implémentation, collecte alphabétique, vocabulaire CSV dans les prompts).

## 3. Principes non négociables (garde-fous contre les impasses)

P1. Preuve avant verdict. Aucune transition done sans contrôle exécuté et réussi sur l'arbre livré. La sortie d'un modèle n'est jamais une preuve ; l'observation d'un contrôle exécuté l'est.

P2. Ports et adaptateurs. Les modules métier importent des contrats Nim définis dans `contracts/` ; les dépendances concrètes (nimagent, nimgraph, SQLite, HTTP) sont assemblées à l'entrée du programme. Un module métier qui importe `NimAgentLibrary` ou `nimgraph` directement est un défaut d'architecture.

P3. Autorité unique par concern. Un seul ledger budgétaire (NimFactory). Un seul journal d'exécution (RunStore). Une seule couche d'outils par exécution. Un seul chemin d'appel modèle (BrokerPort). Le doublon est interdit même s'il est fonctionnel.

P4. Idempotence et attribution. Toute commande mutante porte un `command_id` ; tout effet passe par une acquisition atomique (`RunStore`). Le rejeu ne re-dépense pas.

P5. Économie mesurée. Aucune allégation d'économie sans chiffre du banc (section 9, phase 4). Les montants sont des entiers micro-USD ; l'inconnu n'est pas zéro.

P6. Frontends minces. CLI, API, Studio consomment les mêmes commandes du service et projettent les mêmes reçus. Aucune logique métier dans un frontend ; la projection ne déduit jamais un verdict (T8).

P7. Anti-érosion. Les corrections se posent sur les contrats et leurs tests, pas en correctifs empilés sur le parcours de démonstration. Les parcours CSV et carnet deviennent corpus de régression figé ; toute capacité nouvelle doit passer par un contrat versionné.

P8. Culture du reçu. Chaque livraison : SHA source, empreinte du binaire, commandes de reproduction, tests ajoutés, limites. Une capacité revendiquée est vérifiée par quelqu'un d'autre que son auteur avant d'être épinglée.

## 4. Architecture cible

```
src/nimfactory/
  contracts/     # schémas v0.2, codecs, fixtures positives/négatives, registre de versions
  store/         # ArtifactStore (F1 corrigé), snapshots/read-sets, RunStore (F3 corrigé), leases
  budget/        # BudgetLedger (F14 corrigé), BrokerPort, registre de bindings
  context/       # RepoMap, chambres, fragments, ordres de préparation, SeedAssembler, cache, EvidencePort
  project/       # TaskIntent, planificateur, Recipe, CheckSpec/CheckRunner, VerdictLedger, ReflectionLoop
  mission/       # ChangeSet apply, arbres candidats, manifestes d'arbre, StepRunner
  agents/        # AgentSpec, AgentBuilderPort, NimagentAdapter, Mandate, HostServices
  runtime/       # ExecutorPort, EngineExecutor (exécuteur M1 requalifié), NimgraphExecutor (optionnel)
  service/       # CommandAPI (idempotence, epoch), Events NDJSON, projections
  cli/, studio/  # frontends
```

Flux nominal d'une mission :

demande → TaskIntent → plan (steps, checks) → pour chaque étape prête : acquisition → préparation du contexte (fragments sous budget) → seed → AgentBuilder.build(AgentSpec) → exécution agent (outils mandatés) → ChangeSet sur arbre candidat → CheckRunner (contrôles sur l'arbre) → VerdictLedger → commit d'arbre ou révision motivée → done quand la règle P1 est satisfaite.

## 5. Contrats v0.2 (extraits normatifs)

Conventions conservées de la v0.1 : champ `schema` avec nom et version, rejet fermé des versions majeures inconnues, canonicalisation JCS/RFC 8785 + SHA-256, montants en chaînes d'entiers micro-USD, durées en ms entières, dates UTC ISO 8601, identifiants opaques. Les schémas complets vivent dans `contracts/` avec fixtures positives et négatives ; les extraits ci-dessous fixent la sémantique.

### 5.1 Vérification et règle done

```nim
type CheckStatus* = enum csExecuted, csFailed, csDeferred, csNotExecuted
type CheckKind* = enum ckCommand, ckOracle, ckStructural
type CheckSpec* = object
  checkId*: CheckId          # stable, référencé par le plan
  kind*: CheckKind
  cmd*: seq[string]          # ckCommand : exécuté sur l'arbre candidat
  oracleRef*: ArtifactRef    # ckOracle : script hors de l'arbre modifiable
  expect*: Expectation       # exit_code, stdout/stderr contains/absent, artifacts attendus
  mandatory*: bool
  timeoutMs*: int64
type CheckResult* = object
  checkId*: CheckId
  status*: CheckStatus
  outcome*: (pass | fail)
  treeRef*: TreeId           # arbre sur lequel le contrôle a tourné
  observation*: ArtifactRef # sortie brute, jamais résumée par le modèle
  exitCode*: int
  ranAt*: int64              # epoch ms
```

Règle done (implémentée dans RunStore, transaction unique) :

```
done(mission m, version v) ⇔
  finalTree(m) existe
  ∧ ∀ c ∈ mandatoryChecks(v) : c.status = csExecuted ∧ c.outcome = pass ∧ c.treeRef = finalTree(m)
  ∧ aucun contrôle en csDeferred sur finalTree(m)
```

Témoins T1/T2/T3 doivent échouer cette règle. Un contrôle `ckOracle` vit hors de l'arbre modifiable par le builder (périmètre vérifié par manifeste). Une sortie non vide n'est jamais un succès sans `expect` satisfaite.

### 5.2 Attribution, epoch, idempotence

```nim
type ActivationKey* = object
  missionId*: MissionId; planVersion*: int; stepId*: StepId; branch*: string
type Lease* = object
  attemptId*: AttemptId; epoch*: int; owner*: string; expiresAt*: int64
type AcquireResult* = enum aqAcquired, aqBusy(lease), aqRecovered(lease)
proc acquire*(rs: RunStore, key: ActivationKey, ttlMs: int64): AcquireResult
proc heartbeat*(rs: RunStore, lease: Lease): bool
proc release*(rs: RunStore, lease: Lease, outcome: AttemptOutcome): void
```

Sémantique : acquisition dans une transaction SQLite (`INSERT` conditionnel atomique) ; une activation possédée par bail valide est refusée ; bail expiré → récupération avec incrément d'epoch ; un résultat portant un epoch périmé est refusé et journalisé, jamais appliqué. Toute commande mutante porte `command_id` : le RunStore retourne le reçu d'origine au rejeu, sans nouvel appel fournisseur. Test discriminant : deux `project step` concurrents sur la même étape → exactement un envoi fournisseur.

### 5.3 Tâches et ensembles de changements multifichiers

```nim
type TaskIntent* = object
  taskId*: TaskId
  goal*: string
  requirements*: seq[Requirement]      # id, texte, caractère obligatoire
  expectedOutputs*: seq[ExpectedOutput] # chemins/artefacts/canaux (stdout, fichier…)
  acceptanceChecks*: seq[CheckId]
  sourceRefs*: seq[ArtifactRef]        # formulation originale conservée
type FileOp* = object
  path*: string
  opKind*: (foCreate | foReplace | foPatch)
  base*: TreeId
  content*: ArtifactRef               # contenu complet, ou patch ancré
type ChangeSetProposal* = object
  stepId*: StepId
  ops*: seq[FileOp]                   # ≥ 1, cohérence vérifiée en bloc
  postconditions*: seq[CheckId]
  rationale*: string
```

Application : sur arbre candidat isolé (worktree ou snapshot), identité d'arbre par manifeste de contenu recalculé (SHA-256 des fichiers, jamais une variable d'environnement), commit d'ensemble seulement après vérification. L'implémenteur peut livrer plusieurs fichiers interdépendants en une proposition ou en étapes liées sur le même arbre accepté.

### 5.4 Réflexion (boucle de révision)

```nim
type RevisionProposal* = object
  revisionId*: RevisionId
  motivation*: string            # blocage/échec constaté, avec références aux reçus
  planDelta*: PlanDelta          # étapes ajoutées/modifiées/supprimées, explicites
  invalidates*: seq[StepId]      # étapes dont les preuves dépendent des changements
  progressClaim*: string         # ce qui change et permet de retenter
type ReflectionPolicy* = object
  maxIdenticalRevises*: int      # refus si motivation+delta identiques à une révision antérieure
  onExhausted*: (escaladeUtilisateur | blocage)
```

Invariants : une révision ne détruit pas les travaux valides ; les preuves des étapes non invalidées restent comptées comme acquises ; une révision doit déclarer explicitement ce qu'elle invalide ; deux révisions équivalentes de suite sont refusées (progrès obligatoire). La « réflexion » du modèle est une proposition ; la décision appartient au moteur sur la base des reçus.

### 5.5 Budget

```nim
type Reservation* = object
  reservationId*: ReservationId; attemptId*: AttemptId
  scope*: BudgetScope            # imbriquée : mission > run > préparation > tentative
  amountMicroUsd*: string; state*: (reserved | settled | unknown | released)
proc reserve*(l: BudgetLedger, scope: BudgetScope, est: MicroUsd, attempt: AttemptId): Reservation
proc settle*(l: BudgetLedger, r: Reservation, usage: UsageReceipt): void   # idempotent par attemptId
proc markUnknown*(l: BudgetLedger, r: Reservation): void                  # après émission, avant réponse
proc releaseBeforeSend*(l: BudgetLedger, r: Reservation): bool             # seulement si non-envoi établi
```

Règles : réserver avant tout envoi ; une tentative interrompue après émission reste unknown, jamais zéro ni libérée ; plafonds imbriqués consommés du parent ; écritures atomiques (pas de valeur négative, pas de réservation incohérente après panne : les vecteurs d'acceptation de la vague A sont les tests de non-régression du ledger). Le plafond de requêtes par session du SDK reste un garde locale ; le ledger est l'autorité monétaire.

### 5.6 Contexte et frugalité

```nim
type FragmentKind* = enum fkInstruction, fkTask, fkMemory, fkEvidence, fkToolGuidance
type Fragment* = object
  fragmentId*: FragmentId; kind*: FragmentKind
  contentRef*: ArtifactRef      # texte exact, extrait ou synthèse dérivée (champ derivation)
  coversRequirements*: seq[RequirementId]
  required*: bool; estTokens*: int
type PrepOrder* = object
  stage*: string; purpose*: string
  maxInputTokens*: int; outputReserveTokens*: int
  recipeRef*: RecipeRef; snapshotRef*: SnapshotRef
type Seed* = object
  seedId*: SeedId; fragments*: seq[Fragment]; binding*: ModelBinding
  receipt*: PreparationReceipt  # inclusions, omissions et raisons, comptage (mode, marge)
type PreparationReceipt* = object
  included*: seq[FragmentId]; omitted*: seq[(FragmentId, reason)]
  tokenAccounting*: (mode: measured | estimated, inputTokens, margin)
  budgetScope*: BudgetScope
```

Politique : sélection déterministe d'abord ; les fragments requis qui dépassent la capacité produisent blocked avec insuffisance, jamais une troncature silencieuse ; les petites décisions assistées par modèle (sélection d'identifiants, classement de passages, extraction de champs) passent par BrokerPort avec validateur de sortie et escalade bornée (`max_sends`, `on_exhausted: blocked`) ; cache clé sur (schéma, étape, read-set exact, snapshot, recette, producteur, configuration) avec dépendances négatives conservées (recherche vide, absence de fichier). Aucun appel modèle hors BrokerPort, y compris dans les préparateurs.

### 5.7 Recettes (dé-spécialisation)

```json
{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.python.sqlite",
  "detect": {"files": ["requirements.txt", "app.py"], "language": "python"},
  "scaffold": null,
  "build": ["python3", "-m", "compileall", "."],
  "run": ["python3", "app.py"],
  "checks": [{"check_id": "chk-http-loan", "kind": "oracle", "oracle_ref": "…"}],
  "env": {}
}
```

Le moteur ne contient aucun nom de fichier, seuil, vocabulaire ou critère propre au CSV ou aux prêts : ces éléments migrent vers les recettes et les missions. Les consignes de planification reçoivent l'intention et la recette, jamais un métier câblé. Le corpus CSV/carnet devient fixtures de régression uniquement.

### 5.8 Builder d'agents (composant NimFactory)

```nim
type AgentSpec* = object
  roleId*: RoleId
  binding*: ModelBinding          # résolu via BrokerPort, jamais un nom de modèle en dur
  tools*: seq[ToolRef]             # issus du ToolCatalog NimFactory
  mandate*: MandateRef             # permissions et portée d'effets, versionnées
  context*: PrepOrder             # rattachée à l'étape courante
  budgetScope*: BudgetScope
  limits*: RunLimits              # pas, jetons, temps
type AgentHandle* = object
  run*: proc(seed: Seed): AgentResult
  abort*: proc(): void
type AgentBuilderPort* = object
  build*: proc(spec: AgentSpec, host: HostServices): AgentHandle
type HostServices* = object
  confirm*: proc(req: ConfirmRequest): ConfirmDecision  # routée vers CLI/IDE, avec provenance
  acquire*: proc(key: ActivationKey): AcquireResult
  ledger*: BudgetLedger
  artifacts*: ArtifactStore
```

L'AgentBuilder est la propriété de NimFactory : il instancie les agents, leur contexte et leurs mandats depuis les specs. L'adaptateur NimAgent (section 7) l'exécute sur le SDK. `ConfirmRequest` porte la provenance (mission, étape, command\_id) : une approbation est persistante et rejouable ; deux demandes identiques pour le même command\_id produisent un seul effet.

### 5.9 Service, événements, frontends

```nim
type CommandEnvelope* = object
  commandId*: CommandId
  kind*: (ckStartMission | ckRevise | ckPause | ckResume | ckStep | ckInspect | …)
  expectedPlanVersion*: int      # contrôle optimiste
  payload*: JsonNode
```

Sortie machine : NDJSON sur stdout, diagnostics humains sur stderr, codes de sortie 0/2/3/4/130. Flux d'événements versionné (activation, transition, contrôle, verdict, usage, révision) : Studio et la CLI projettent exclusivement depuis ces événements et reçus ; un contrôle non exécuté s'affiche comme tel ; la projection ne calcule jamais un verdict.

## 6. Constats → solutions (traçabilité)


| Constat                                                | Solution                                                                                              | Réf.     |
| ------------------------------------------------------ | ----------------------------------------------------------------------------------------------------- | -------- |
| done sur preuve textuelle (T1–T3)                      | CheckSpec/CheckRunner + VerdictLedger + règle done transactionnelle ; oracles hors arbre              | 5.1      |
| Attribution non atomique, révisions concurrentes       | Lease/epoch dans RunStore, idempotence par command\_id, version de plan optimiste                     | 5.2      |
| Révisions identiques en boucle, travaux valides perdus | RevisionPolicy : progrès obligatoire, invalidation explicite, preuves conservées                      | 5.4      |
| Une étape = un fichier, collecte alphabétique          | TaskIntent + ChangeSet multifichier + RepoMap (carte fichiers/symboles sous budget)                   | 5.3, 5.6 |
| Vocabulaire métier câblé                               | Recettes ; migration du métier vers fixtures ; aucun nom propre dans le moteur                        | 5.7      |
| callTool nu permissif côté SDK                         | Règle d'adaptateur : exécution uniquement par la boucle de l'agent ; test de non-contournement        | 7.1      |
| Comptabilité fausse (F14)                              | Vecteurs d'acceptation de la vague A comme tests de non-régression ; protocole reserve/settle/unknown | 5.5      |
| Économie non prouvée                                   | Pipeline frugal + banc de mesure obligatoire avant toute allégation                                   | 5.6, 9   |
| Studio déduit des succès                               | Projection sur verdicts uniquement                                                                    | 5.9      |
| Défauts F0/F1/F3/F4/F14                                | Correction par vecteurs d'acceptation (chaque défaut relevé devient un test)                          | 8, 9     |
| Duplication des piles tierces                          | Une couche d'outils, un broker, un ledger, un journal ; ExecutorPort avec backend unique par run      | 4, 7     |
| Dépendance aux demandes tierces incertaines            | Matrice de repli : chaque capacité a un porteur NimFactory                                            | 7.3      |
| Érosion par empilement                                 | P7 : contrats d'abord, corpus de régression figé                                                      | 3        |


## 7. Briques tierces : ce qui est exploitable aujourd'hui

### 7.1 NimAgentLibrary (épinglage et règles d'usage)

Exploitable à la pointe du jour, après exécution de la suite hors ligne du SDK sur le serveur neuf : `newAgent` et construction explicite (post #43), `ToolRegistry` + macro `llmTool`, niveaux de sécurité (`secStandard`, `secCognitif`), `confirmationHandler` injectable, `runStructured[T]`, comptage d'usage, compaction, outils workspace durcis (symlink-safe, SSRF), mémoire durable à portée, délégation bornée, client MCP.

Règles d'usage dans l'adaptateur `agents/nimagent_adapter.nim` :

- La porte de sécurité vit dans `src/nimagent/core/execution.nim` du SDK : tout appel d'outil passe par la boucle de l'agent. Interdiction absolue d'appeler `tools/registry.nim:callTool` directement (il valide les arguments puis invoque sans porte). Test de non-contournement obligatoire : un appel direct sur un outil exigeant confirmation doit échouer côté adaptateur.
- Le `confirmationHandler` est câblé sur `HostServices.confirm`, avec provenance et persistance de la décision (5.8).
- Les usages remontés par le SDK alimentent `BudgetLedger.settle` ; les refus structurés du SDK sont convertis en refus typés du contrat NimFactory, jamais en texte muet.
- Épinglage : `nimagent` en dépendance de chemin vers un checkout figé à un SHA exact (`SOURCE_REVISION`), reconstruit et suite hors ligne exécutée en phase 0. Candidat : `4ff0a71` ; repli : `bf22665` (dernier pin qualifié avec NimFactory). La CI du SDK doit être verte avant tout repin ; l'état de la PR #36 est vérifié en phase 0.

### 7.2 nimgraph (usage optionnel, sous qualification)

Exploitable si requalifié indépendamment (le dépôt a été produit en une journée par des agents, sans contre-vérification) : le noyau seul — `src/core/` (ids, delta, state, graph, validate, runtime, trace, checkpoint) — importable comme bibliothèque (paquet sans dépendance externe). Usage retenu : backend optionnel de `ExecutorPort` pour l'exécution de workflows composés (sous-plans parallèles), en arrière du `EngineExecutor` (exécuteur M1 requalifié, défaut). Ne pas consommer en phase 1–4 : les couches `llm/`, `tools/`, `store/` de nimgraph, ses fournisseurs natifs et son budget EUR dupliqueraient le broker, les outils et le ledger de NimFactory. Si le backend nimgraph est activé : génération du `GraphDef` en JSON selon son SPEC v1, sémantique restreinte au sous-ensemble exprimable aussi par l'EngineExecutor (map/join all\_required, first\_success), attribution et comptabilité toujours côté RunStore/Ledger NimFactory.

### 7.3 Matrice de repli (les demandes non livrées ne bloquent rien)


| Capacité demandée aux tiers                    | Porteur NimFactory si non livrée                                |
| ---------------------------------------------- | --------------------------------------------------------------- |
| Attribution atomique, epoch, reprise multi-run | `store/runstore.nim` (5.2) — porteur de toute façon             |
| Comptabilité injectable côté SDK               | `budget/` autour des appels (5.5) : c'est NimFactory qui compte |
| Export d'événements                            | `service/events.nim` (5.9), déjà la source de Studio            |
| Contrat d'assemblage de contexte côté SDK      | `context/` (5.6) — le seed est assemblé côté NimFactory         |
| Confirmation routable avec provenance          | `HostServices.confirm` dans l'adaptateur (5.8)                  |
| Politiques de jointure étendues                | Restriction à all\_required + first\_success sur EngineExecutor |
| Porte callTool côté SDK                        | Règle d'adaptateur + test de non-contournement (7.1)            |
| Gel de surface publique SDK                    | Épinglage par SHA + adaptateur isolé dans un seul module        |


## 8. Refonte : conservé, refactoré, remplacé

Conservés : contrats F0 (durcis), ArtifactStore F1 (identités corrigées), journal F3 (epoch corrigé), graphe/validateur F4 (ports et cycles corrigés), exécuteur M1 (requalifié, derrière ExecutorPort), apply (étendu), Studio (service conservé, projection refaite), CLI.

Remplacés : `project/verify.nim` (prédicats textuels → CheckRunner), `project/plan_context.nim` (collecte alphabétique monofichier → RepoMap + PrepOrder + TaskIntent), la partie de `project/pipeline.nim` qui décide done et gère la réparation (→ orchestrator + ReflectionLoop + règle done transactionnelle).

Refactorés : `pipeline.nim` → `service/` (commandes idempotentes) + `project/orchestrator` ; les sélecteurs et vocabulaire métier → recettes et fixtures ; les patches injectés (`inject/step_*.json`) → corpus de régression uniquement, jamais sur la route de production.

Règle de migration : l'ancien parcours CSV et le carnet de prêts sont rejoués comme tests dorés après chaque phase ; leur comportement observé (pas leurs verdicts internes) doit rester reproductible.

## 9. Plan de mise en œuvre

### 9.0 Logique d'enchaînement des phases

L'ordre suit les dépendances de fiabilité, pas les lots de la v0.1 :

- La règle done (phase 1) conditionne tout ce qui s'appuie sur un verdict : la révision (3), la mesure d'économie (4), l'IDE (5) et la qualification (6). Construire la réflexion ou l'IDE au-dessus d'un verdict fausse reconstruit du faux.
- L'attribution et l'idempotence (phase 2) conditionnent tout ce qui touche la mission depuis plusieurs points (agents parallèles, CLI + Studio) : sans elles, chaque accès concurrent double la dépense ou écrase un reçu.
- La dé-spécialisation (phase 3) conditionne le transfert (6) : un moteur câblé sur le CSV ne peut pas quitter son démonstrateur.
- La frugalité (phase 4) ne se mesure utilement qu'au niveau de généralité atteint en 3 ; le banc construit plus tôt mesurerait le démonstrateur, pas le produit.

Parallélisation recommandée pour une équipe : 1 et 2 partagent le RunStore (séquence sur ce module, parallélisme ailleurs : contracts d'un côté, service de l'autre) ; la projection Studio (5) peut démarrer dès la fin de 2, sur le flux d'événements stabilisé ; le squelette du banc (4) peut démarrer dès le gel des contrats 5.6. La phase 6 n'est jamais parallélisée avec les autres : elle exige un gel.

Porte de sortie commune : aucune phase ne se déclare terminée par ses livrables ; elle se termine quand son critère d'acceptation a été rejoué par un agent autre que son auteur (P8). Après la phase 6, le cycle reboucle : chaque échec de qualification redevient un défaut des phases 1–5, avec vecteur d'acceptation.

### 9.1 Phase 0 — Amorçage et visionnage

Logique : sur un serveur vierge, établir la base de faits dont découle tout le reste. Aucune correction en phase 0, même évidente : ce qui semble un bug à corriger est d'abord un fait à consigner.

Livrables : carnet de bord du serveur (SHAs, empreintes des binaires, versions Nim/GCC/Nimble, résultats des suites hors ligne des trois dépôts) ; état de la CI NimAgentLibrary et de la PR #36 ; rejeu des témoins T1/T2/T3 avec traces complètes, en notant qu'ils réussissent encore du mauvais côté — c'est la cible à faire échouer ; inventaire des divergences entre la pointe courante et les chemins documentés (section 11).

Acceptation : chaque affirmation du carnet est reproductible par une commande consignée dans le carnet.

Garde-fou : la phase 0 ne fusionne rien et ne modifie rien hors du carnet.

### 9.2 Phase 1 — Règle done et corrections de la vague A

Logique : c'est le verrou du produit. On corrige d'abord les composants de socle (F0, F1, F3, F4, F14) parce que la règle done s'exécute dessus : transactions du journal, identités d'artefacts, epoch, validation des graphes, réservations. Un verdict fiable sur un socle faux reste un faux verdict.

Modules : `contracts/` (schémas v0.2 et fixtures), `store/` (identités F1, epoch F3, réservations F14), `project/checks` (CheckRunner), `store/runstore` (règle done transactionnelle), `mission/` (manifestes d'arbre par empreinte de contenu).

Livrables : registre de schémas v0.2 avec fixtures positives et négatives ; un vecteur d'acceptation par défaut de la vague A (le défaut relevé devient un test rouge puis vert) ; CheckRunner avec `ckCommand`, `ckStructural` puis `ckOracle` ; VerdictLedger ; règle done transactionnelle (5.1) ; manifeste d'arbre recalculé depuis les fichiers.

Acceptation : T1/T2/T3 bloqués, et conservés comme tests permanents ; suite vague A verte, vecteurs compris ; un run réel (fournisseur simulé, puis API sous enveloppe bornée) atteint done uniquement par contrôle exécuté et réussi sur l'arbre final ; un contrôle non exécuté n'est jamais présenté comme réussi, dans aucun reçu.

Garde-fous : l'oracle reste hors de l'arbre modifiable par le builder (périmètre vérifié par manifeste) ; l'observation stockée est la sortie brute du contrôle, jamais un résumé de modèle.

### 9.3 Phase 2 — Attribution, idempotence, service

Logique : la moindre mise en concurrence d'accès (deux agents, deux clients, un redémarrage) casse les reçus et double les dépenses sans acquisition atomique. Le service unifié est la condition de P6 et de toute la surface IDE.

Modules : `store/runstore` (leases, epoch), `service/` (CommandAPI, événements), `cli/` et `studio/` en qualité de clients uniquement.

Livrables : acquire/heartbeat/release avec epoch (5.2) ; CommandEnvelope avec idempotence par command\_id ; version de plan optimiste (refus propre d'un conflit) ; flux d'événements NDJSON versionné avec registre de schémas d'événements.

Acceptation : deux `project step` concurrents sur la même étape → exactement un envoi fournisseur ; rejeu d'un command\_id → reçu d'origine servi, sans nouvel appel ; un résultat d'epoch périmé refusé et journalisé ; la même commande pilotée depuis la CLI et Studio donne le même reçu ; un événement de contrôle non exécuté est projeté comme tel.

Garde-fous : aucun rejeu automatique d'une opération d'issue inconnue ; pas de logique métier introduite dans les frontends ; tests de panne aux points d'arrêt (avant/après acquisition, avant/après commit, avant/après publication).

### 9.4 Phase 3 — Généralisation et réflexion

Logique : avec un verdict fiable (1) et des travaux protégés par attribution (2), le moteur peut élargir son terrain (multi-fichier, dépôts inconnus) et réfléchir : la révision ne conserve des preuves que si les preuves sont fiables, et n'invalide proprement que si les travaux sont identifiés.

Modules : `context/repomap`, `project/` (TaskIntent, planificateur, recettes, ReflectionLoop), `mission/` (ChangeSet multifichier, arbres candidats).

Livrables : RepoMap sous budget (carte fichiers/symboles, priorisée par l'intention, en remplacement de la collecte alphabétique) ; recettes (5.7) et migration intégrale du métier CSV/prêts vers fixtures ; ChangeSet multifichier avec commit d'ensemble après vérification ; RevisionProposal/ReflectionPolicy (5.4) ; réparation post-échec bornée, branchée au même run, avec budget et critère de progrès.

Acceptation : une mission multifichier sur un dépôt inconnu non-Nim (autres noms, autre disposition) passe par le même moteur sans changement de code ; une exigence modifiée en cours conserve les preuves encore valides et n'invalide que les étapes dépendantes ; deux révisions équivalentes consécutives sont refusées ; la réparation est motivée par le blocage observé et transmet le diagnostic au réparateur (diff, candidat, extraits) ; le retour arrière conserve l'arbre accepté.

Garde-fous : aucune voie rapide ne contourne la règle done ; aucun seuil, nom de fichier ou vocabulaire métier dans le moteur ; les sélecteurs reçoivent l'intention et la recette.

### 9.5 Phase 4 — Frugalité et mesure

Logique : l'économie est une contrainte d'architecture, mais elle n'existe pour le projet que mesurée, et elle ne se mesure utilement qu'au niveau de généralité de la phase 3. Le pipeline frugal (5.6) remplace l'envoi des premiers fichiers alphabétiques par une sélection sous budget traçable.

Modules : `context/` complet (fragments, SeedAssembler, cache), `budget/` (BrokerPort, routes).

Livrables : fragments/PrepOrder/PreparationReceipt ; BrokerPort avec routes versionnées (validateur de sortie, escalade bornée `max_sends`, `on_exhausted: blocked`), comptage réel de la requête complète (messages, schémas, enveloppes) ; cache à read-set avec dépendances négatives conservées ; banc de mesure sur corpus fixe de missions, tourné hors ligne sur fournisseurs simulés.

Acceptation : comparaison mesurée assemblage naïf vs pipeline préparé sur le même corpus : jetons totaux par rôle, coût par livraison y compris les échecs, latence, interventions ; insuffisance de fragments requis → blocked documenté, jamais une troncature silencieuse ; un fragment requis omis fait échouer la préparation ; une modification ciblée n'invalide que les préparations dépendantes. Les chiffres sont publiés dans `docs/qa/` ; toute allégation d'économie postérieure cite ce banc.

Garde-fous : les campagnes réelles du banc exigent une enveloppe explicite ; les évaluateurs LLM éventuels comptent dans le coût total.

### 9.6 Phase 5 — IDE de workflow

Logique : l'IDE ne s'édifie que sur des événements fiables (2) et des verdicts honnêtes (1). C'est la surface de contrôle profond : pas à pas, révision assistée, comparaison de candidats — le même moteur, jamais une seconde implémentation.

Modules : `studio/` (projection, commandes de contrôle), `service/` (commandes pause/réviser/réaffecter/comparer/reprendre), `cli/` en parité.

Livrables : projection exclusivement alimentée par les événements et reçus (verdict par contrôle, origine de chaque diff, arbre prévisualisé, coût par étape) ; commandes de contrôle complètes avec idempotence ; confirmation humaine avec provenance (HostServices.confirm) ; rejeu de command\_id côté IDE sans nouvelle dépense.

Acceptation : parcours à deux onglets rejoué : consultation pendant travail, pause après étape, révision, diff, reprise, rejeu du même command\_id sans nouvel appel ; un contrôle non exécuté affiché comme tel ; une intervention humaine enregistrée avec sa provenance et sa conséquence ; aucune décision métier calculée côté projection.

Garde-fous : la projection ne peut jamais transformer un état en verdict ; un nouveau projet doit pouvoir ajouter un contrôle sans changer le rendu Studio.

### 9.7 Phase 6 — Qualification de transfert

Logique : la frontière entre démonstrateur et produit. Le binaire est figé avant la révélation des objectifs ; l'évaluateur réserve scénarios, données et oracles, hors du contexte du builder.

Livrables : deux missions réservées (A : création depuis dossier vide ; B : dépôt inconnu dans un autre langage, objectif traversant plusieurs fichiers), une modification d'exigence en cours de mission, une interruption/reprise ; rapport par scénario : verdict indépendant, arbre livrable ou première erreur, contrôles observés, origine de chaque diff, interventions humaines, coût total y compris les échecs.

Acceptation : le verdict est rendu par l'oracle indépendant sur l'arbre livré ; un échec inédit est un résultat de qualification, conservé avec sa dépense ; toute correction reçoit un nouveau candidat figé et une nouvelle mission réservée.

Garde-fous : aucune solution embarquée pour les missions ; les assertions de l'évaluateur restent hors de l'arbre et du contexte du builder ; les routes injectées sont comptées séparément des routes réelles.

## 10. Gouvernance

CI obligatoire et verte avant toute fusion (suites hors ligne, coût nul). Une capacité revendiquée est vérifiée indépendamment avant épinglage. Gel de candidat avant toute mission de qualification. Les demandes aux dépôts tiers restent ouvertes mais aucune phase n'en dépend (7.3). Modifications de contrat : proposition au registre des schémas, fixtures, deux consommateurs indépendants lisant les mêmes fixtures. Interdits : fork du Message du SDK, second système de messages, appel fournisseur hors BrokerPort, verdict déduit côté frontend, métier câblé dans le moteur.

### 10.1 Décision demandée : passage sous la licence de NimAgentLibrary (non libre)

Décision demandée au propriétaire : faire passer le dépôt nimfactory de sa licence courante (Apache-2.0, champ `license` de `nimfactory.nimble`) à la même licence non libre que NimAgentLibrary (« Proprietary », politique propriétaire intermédiaire : source privée, aucune version source publique autorisée par défaut, toute publication future décidée séparément).

Modalités demandées :

- La bascule s'applique aux révisions futures ; les révisions antérieures restent sous Apache-2.0, dans les limites de changement de conditions rappelées par le LICENSE de NimAgentLibrary.
- Mise à jour du champ `license` du nimble et du fichier LICENSE sur le modèle exact du dépôt NimAgentLibrary.
- Aucun code tiers n'est re-licencié : le code de nimgraph (MIT), s'il est importé un jour (7.2), conserve sa licence et ses mentions de droits.
- La bascule est effectuée par le propriétaire dans un commit unique et dédié, référencé dans le carnet de bord ; les codeurs ne l'effectuent pas eux-mêmes et n'écrivent aucun fichier de licence.
- Conséquence opérationnelle pour l'équipe : le dépôt et ses binaires ne sont ni publiés ni distribués sans décision explicite ; les reçus et documents restent internes au dépôt.

## 11. Annexe — commandes d'amorçage (phase 0)

```bash
git clone https://github.com/ThomasValbret/nimfactory.git && cd nimfactory
git checkout 72dbd5b   # pointe de référence ; figer par la suite le SHA livré
nimble build && nimble test
# SDK : checkout figé, suite hors ligne
git clone https://github.com/ThomasValbret/NimAgentLibrary.git /opt/NimAgentLibrary
git -C /opt/NimAgentLibrary checkout --detach 4ff0a71 && echo 4ff0a71… > /opt/NimAgentLibrary/SOURCE_REVISION
nimble --nimbleDir:… -y install /opt/NimAgentLibrary
# témoins défectueux (doivent encore réussir du mauvais côté avant la phase 1)
python3 fixtures/loan_notebook/oracle/verify_studio_change.py --help   # oracle indépendant
# répertoires de référence : docs/qa/loan_notebook/20261123T190239Z, docs/qa/project_run/
```

Les chemins de témoins sont ceux vérifiés aux SHA `aad1a9b`/`0bceba8` ; toute divergence constatée sur la pointe courante est consignée dans le carnet de bord de la phase 0, pas corrigée silencieusement.

### M12-R0 — Observabilité privée des essais live (2026-12-09)

Après restitution expérimentale 08208df, réutiliser le hook transport et le journal natif NimAgentLibrary épinglé. Capture opt-in dans répertoire privé opérateur ; intentions et échanges réels distincts, corrélation budget/instance/tentative, aucune seconde autorité ni appel modèle. Voir docs/deliveries/M12_R0_PRIVATE_LIVE_TRACES.md. Le hook transport post-réponse n’est pas une garantie de capture sur crash ni une preuve de comptabilité ; fermeture des trous SDK et qualification complète de concurrence restent à traiter séparément. R1–R6 priorisés avant orchestration adaptative.

### M12-R1a — Vérité de la clôture (2026-12-09)

Suite à deux faux done live L17-B1, séparer le brief hôte du contrat proposé, conserver les obligations explicitement admises lors des révisions, et bloquer la clôture/supervision globale des missions de code à contrat explicite sans reçu comportemental. Voir docs/deliveries/M12_R1_OBJECTIVE_TRUTH.md. Les recettes hôte historiques et contrats synthétisés restent à migrer explicitement ; R2/R3 complèteront les contrôles typés et la couverture réelle des exigences. Pas de nouvelle autorité de preuve.

### M12-R1b — Identités d'exigences et amendements de contrôles (2026-12-09)

Les identifiants de contrôle sont conservés ; l'empreinte du contenu des exigences est séparée de plan_version. Un opérateur peut remplacer explicitement les checks finaux d'un contrat explicite non scellé via revise, sous version/empreinte attendues et command_id ; le modèle ne peut ni autoriser la modification ni réintroduire un contrôle retiré. Voir docs/deliveries/M12_R1B_REQUIREMENTS.md. Les fichiers attendus, exclusions et brief restent intacts ; amendements de leur portée et couverture sémantique restent hors lot.

### M12-R2a — Contrôles de commande typés (2026-12-09)

Le token versionné command_case:JSON compile vers CheckSpec/CheckRunner existants, avec argv explicite, exit_code, timeout borné et assertions exactes ou JSON strict sur stdout/stderr. Invocation Python/Node restreinte aux chemins locaux admis, preuves physiques préservées à la clôture. Validation avant publication du plan ; fixtures existantes vérifiées, génération d'entrées indépendantes et toolchains compilées à traiter en R2b. Voir docs/deliveries/M12_R2A_COMMAND_CASES.md.

### M12-R2b1 — Vérification des programmes compilés (2026-12-09)

Les cas inline de commande reconnaissent Nim et Go. Le CheckRunner construit la commande de compilation depuis une recette fixe hôte, compile dans un dossier temporaire hors arbre, exécute le binaire avec argv exact, vérifie séparément compilation, empreinte du binaire et sortie d'exécution. Voir docs/deliveries/M12_R2B1_COMPILED_CASES.md. Les fixtures indépendantes, stdin et oracles restent R2b2 ; pas de garantie de sandbox compilateur.

### M12-R2b2 — Données d'essai indépendantes et stdin (2026-12-09)

Les cas inline peuvent porter des données textuelles figées par contrat (fixture_inputs avec @fixture:nom dans argv, stdin_text borné). Le runner matérialise hors candidat, vérifie les empreintes des entrées et conserve argv physique, manifestes et preuves. Le ledger conserve aussi le CheckResult réel d'oracle hôte. Voir docs/deliveries/M12_R2B2_INDEPENDENT_INPUTS.md. R3 admission et couverture sémantique ensuite.

### M12-R3a — Admission déterministe des contrôles déclarés (2026-12-09)
Les plans explicites sont examinés avant publication et avant coercition : tokens inconnus, attentes absentes, contrat explicite invalide et objectif de code sans contrôle comportemental concret sont refusés. Les reçus d'admission relient les obligations déclarées aux étapes et à la clôture, sans prétendre prouver l'exhaustivité sémantique du brief. Le chantier R3b doit couvrir l'extraction indépendante des exigences, les cas discriminants et la couverture réelle. Voir docs/deliveries/M12_R3A_OBJECTIVE_ADMISSION.md.

### M12-R3b — Revue indépendante des exigences du brief (2026-12-10)
Mode strict expérimental NIMFACTORY_REQUIRE_BRIEF_COVERAGE=1 pour les plans modèle. Extraction distincte du brief seul, inventaire ancré sur citations exactes, revue indépendante du contrat R3a, rattachement de chaque exigence aux contrôles effectifs. Les exigences de variation nécessitent deux command_case du même programme avec entrées et attentes distinctes ou oracle hôte. Revue réutilise inventaire en révision, ne remplace jamais les preuves physiques. Voir docs/deliveries/M12_R3B_BRIEF_REVIEW.md. Qualification avant activation par défaut ; pas de preuve formelle de couverture, tests de mutation réels à compléter.

### M12-R4a — Nœuds de vérification déterministes (2026-12-10)
Le plan ordinaire admet execution_mode=deterministic_verify et assigned_role=verifier, sans agent ni périmètre d'écriture. Contrôles concrets validés par R3a et exécutés via CheckRunner sur copie externe dont l'identité est comparée à la source. Échec bloquant, aucune génération ni correction automatique de code dans ce nœud. Un nœud en attente ne peut pas être marqué done par un raccourci superviseur. Voir docs/deliveries/M12_R4A_DETERMINISTIC_VERIFY.md. R4b : politique hôte d'itérations, composition et allocation des capacités agentiques.

### M12-R4b — Composition hôte des agents (2026-12-10)
Résolution unique du mode natif pour sizing et dispatch. Composition sur les fichiers réellement présents, plafonds du catalogue v1.1.0, réduction par défaut d'un mandat mono-fichier explicite frais à 8 itérations, outils et sortie bornés, skills dédupliqués. Le profil de tâche peut restreindre max_tool_calls et max_output_tokens. Réutilisation des profils et du runner NimAgent existants. NimGraph reste disponible via l'adaptateur existant, sans nouvelle obligation ni migration du scheduler. Voir docs/deliveries/M12_R4B_HOST_COMPOSITION.md.

### M12-R5a — Récupération des contrôles indisponibles (2026-12-10)
Classification par reçus physiques : configuration/spawn, timeout, intégrité, mixte, comportement ou inconnu. La compilation typée distingue échec build et absence de lancement runtime. Les erreurs d'environnement ne déclenchent plus de réparation codeur ni de révision automatique dans les parcours ordinaires ; candidat et critères conservés sous empreinte, recheck explicite sans modèle lorsque l'identité est intacte. R5b : stratégies de réparation locale et révision de plan. Voir docs/deliveries/M12_R5A_CHECK_RECOVERY.md.

### M12-R5b — Réparation comportementale ciblée (2026-12-11)
Pour les plans explicites, le moteur peut tenter une réparation locale JSON sur le candidat rejeté : un seul fichier écrit et déclaré, échecs command_case comportementaux réellement exécutés sur ce fichier, aucune catégorie hold R5a. Une seule inférence de réparation, contrat intact, cible unique, recheck de tous les contrôles originaux et preuve du même arbre. Reçu local_repair persistant et refus d'une révision automatique simplement renommée après échec. Pas de fallback README sur contrat explicite. Voir docs/deliveries/M12_R5B_TARGETED_REPAIR.md.

### M12-R0b — Corrélation et audit des traces privées (2026-12-11)
Activations ask/revise/step/run liées aux baux et aux tentatives de fournisseur ; intentions/terminaisons privées, empreintes des fichiers, checkpoints du RunStore, rapprochement hors ligne des captures SDK, du ledger et des événements SQLite. Gate scripts/audit_private_trace.py en lecture seule : code 2 si traces incomplètes ; campagne fraîche dédiée et arrêtée exigée. Voir docs/deliveries/M12_R0B_TRACE_RECONCILIATION.md. Avant R6 : qualification de ce gate et traitement des manques détectés ; aucun appel payant.
