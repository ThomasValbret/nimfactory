# AGENTS.md — nimfactory

Règles de travail pour tout agent intervenant sur ce dépôt. Le document de travail de référence est `docs/WORKING_DOCUMENT.md` (v0.2). En cas de divergence entre ce fichier et le document de travail, le document de travail prime ; signale la divergence, ne la corrige pas silencieusement.

## Objet

NimFactory conduit des projets logiciels de la demande en langage naturel jusqu'au livrable exécutable (plan, agents, implémentation, vérification, révision, livraison), dans plusieurs langages, avec deux surfaces sur un même moteur : un builder autonome et un IDE de contrôle de workflow (Studio). L'économie de tokens est une contrainte d'architecture : préparée, mesurée, jamais alléguée.

## Environnement

- Nim &gt;= 2.4.0, Nimble. Vérifié : Linux x86\_64, Nim 2.4.0, GCC 13.3.0.
- La dépendance `nimagent` est un checkout figé à un SHA exact, consigné dans `SOURCE_REVISION` ; installer par chemin Nimble, jamais depuis un index public.
- Interdiction d'ajouter une dépendance sans motif écrit et sans inscription dans le document de travail.

## Commandes

```bash
nimble build         # compiler les binaires
nimble test          # suite hors ligne (Wave A + vecteurs d'acceptation)
nimble testf0        # contrats F0 uniquement
nimble studio        # serveur Studio + client navigateur embarqué
```

Tout test payant (fournisseur réel) exige une enveloppe explicite accordée par le propriétaire : montant, objectif, SHA du candidat. Hors enveloppe : fournisseurs simulés, fixtures et rejeu de réponses enregistrées uniquement.

## Invariants d'architecture (non négociables)

1. Preuve avant verdict. `done` exige des contrôles exécutés et réussis sur l'arbre livré (règle transactionnelle du RunStore). Une sortie de modèle n'est jamais une preuve. Une sortie de contrôle non vide n'est jamais un succès sans expectation satisfaite. Un oracle vérifiant un livrable vit hors de l'arbre que le builder peut modifier.
2. Ports et adaptateurs. Les modules métier n'importent que `contracts/`. Tout import direct de `NimAgentLibrary`, `nimgraph`, SQLite ou HTTP dans un module métier est un défaut à corriger avant revue.
3. Autorité unique. Un seul `BudgetLedger`, un seul `RunStore`, un seul chemin d'appel modèle (`BrokerPort`), une seule couche d'outils par exécution. Pas de doublon, même fonctionnel.
4. Idempotence et attribution. Toute commande mutante porte un `command_id` ; tout effet passe par une acquisition atomique (`lease` + `epoch`) ; le rejeu ne re-dépense pas et ne duplique aucun effet.
5. Économie mesurée. Réservation avant chaque envoi ; une tentative d'issue inconnue reste `unknown`, jamais zéro. Aucune allégation d'économie sans chiffre du banc de mesure.
6. Frontends minces. CLI, API et Studio consomment les mêmes commandes et projettent les mêmes reçus. La projection ne calcule jamais un verdict ; un contrôle non exécuté s'affiche comme tel.
7. Anti-érosion. Une correction passe par le contrat et son vecteur d'acceptation, jamais par un correctif empilé sur le parcours de démonstration. Les parcours CSV et carnet de prêts sont un corpus de régression figé : `inject/` n'est jamais sur la route de production.
8. Pas de métier câblé. Aucun nom de fichier, seuil, vocabulaire ou critère propre à un métier dans le moteur ; les recettes et les missions les portent.

## Interdits absolus

- Appeler `registry.callTool` du SDK directement : la porte de sécurité vit dans la boucle d'exécution de l'agent. Passer par l'adaptateur `agents/` uniquement.
- Appeler un fournisseur LLM hors `BrokerPort`, y compris dans les préparateurs, les vérificateurs ou un script de diagnostic.
- Déclarer une capacité livrée sans reçu : SHA source, empreinte du binaire, commandes de reproduction, tests ajoutés, limites connues.
- Ignorer un champ de contrat inconnu, changer une version de schéma sans fixtures positives et négatives, ou forker le `Message` du SDK.
- Fusionner une branche sans CI verte sur la suite hors ligne.
- Pousser, publier, fusionner ou engager une dépense fournisseur sans mandat explicite de la session ; un agent n'ouvre pas de PR vers main de sa propre initiative.

## Ce qu'on attend de toute intervention

1. Lire la section pertinente du document de travail et le contrat concerné.
2. Écrire d'abord le vecteur d'acceptation : le défaut ou l'exigence devient un test rouge (référence : chaque défaut de la vague A est devenu un test).
3. Implémenter au plus près du contrat ; ne pas élargir le périmètre ; consigner tout écart dans le reçu de livraison.
4. Exécuter la suite hors ligne complète ; rejouer le corpus de régression ; les trois témoins défectueux (T1 route en commentaire, T2 HTTP 200 sans effet, T3 done sans arbre) doivent rester bloqués.
5. Livrer le reçu dans `docs/deliveries/` ou `docs/qa/` au format des reçus existants ; un pair ou l'évaluateur vérifie avant fusion : une capacité revendiquée est vérifiée par quelqu'un d'autre que son auteur.

## Conventions du dépôt

- Messages de commit : `feat:` / `fix:` / `docs:` / `chore:` + sujet impératif.
- Sortie machine : NDJSON sur stdout uniquement ; diagnostics humains sur stderr ; codes de sortie 0 / 2 / 3 / 4 / 130.
- Montants : chaînes d'entiers en micro-USD ; durées : ms entières ; dates UTC ISO 8601 ; identifiants opaques ; canonicalisation JCS (RFC 8785) + SHA-256.
- Reçus et documents en français ; identifiants et schémas en anglais si existants.
- Travailler dans un worktree dédié par mandat ; ne jamais modifier les artefacts non suivis d'un autre mandat.

## Politique par défaut pour /swarm
- Sauf instruction contraire dans mon prompt, exécute tous les workers d'implémentation sur **Gemini 4 Hydrogen**.
- Épingle systématiquement **@verifier** sur **Gemini 4 Carbon** (ou **Gemini 4 Neon** si Carbon est indisponible).
- Alloue une copie de travail isolée (working copy) à chaque worker dès que plus d'un agent modifie du code compilé.
- Interdiction stricte pour un worker de supprimer ou assouplir une assertion de test existante ; @verifier doit inspecter les diffs de tests en premier.
## État courant (section à maintenir à jour à chaque phase)

Pointe de livraison finale M6 au 29 novembre 2026 (`HEAD=72dbd5ba6943f9b6d2dc82396ef280900904995a`, livraison M0–M6 sur base `72dbd5b`, `NimAgentLibrary=bf22665ece77d7149dbe61df959a6024bf6b26f3`, `nimgraph=436d079f1a172d6732a9be5f2cf93b32d309e608` strictement en lecture seule) :
- Contrats v0.2 purs (`contracts.nim` compilable sans `NimAgentLibrary`), séparation Ports & Adapters, règle transactionnelle `done` (`CheckRunner` + `SqliteRunStore`), attribution atomique par bail/époque sans `kill(pid, 0)`, témoins T1/T2/T3 bloqués (`WITNESSES_GREEN`), moteur multi-langages généralisé via `BrokerPort` (incluant clés `AQ.` et tarification `gemini-3.8-flash` / `gemini-3-flash`), assembleur frugal (`5719 -> 2642` jetons, `53.8 %` d'économie mesurée), porte de sûreté `NimagentAgentBuilder` (`0` appel direct `.callTool`), IDE Studio multi-projets/multi-workflows avec SPA pure en Nim/JS.
- Vérifications vertes après dernière édition : `contracts.nim` (`73982 lines [SuccessX]`), `nimble testf0` (`8/8`), `nimble test` (`WAVE_A_TESTS_OK count=17`), `scripts/test_wave_b_m1.sh` (`WAVE_B_M1_OK count=10`), 12/12 suites autonomes, `build/run_e2e --self-test --json` (`46/46 [OK]`), suite E2E hors ligne 4 niveaux (`97 PASS`, `1 SKIP_BROWSER_MISSING`, `2 SKIP_REAL_API_DISABLED`, `0 FAIL`, `0 ERROR`), suite E2E API réelle sur `gemini-3.8-flash` (`2/2 PASS`, `26415` jetons, `31658` micro-USD estimés ; total engagé dans `tests/e2e/.e2e_budget_ledger.json` : ~`3.83 EUR` <= `10.00 EUR`). Reçu complet : [M6_FINAL_DELIVERY.md](docs/deliveries/M6_FINAL_DELIVERY.md).
- Limites connues : `E2E-T1-FA3-006` ignoré (`SKIP_BROWSER_MISSING`, navigateur headless absent de l'hôte) ; `DefaultGeminiModel` conservé à `gemini-2.5-flash` pour compatibilité des tests hors ligne tandis que les appels live courants ciblent `NIMFACTORY_MODEL=gemini-3.8-flash` sur `generativelanguage.googleapis.com/v1beta`.
