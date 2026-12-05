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

M12 P2.1b : candidat NimAgentLibrary 0.5.1 épinglé à `7c8ce9233034fec7aa9743d30cd2a341a764c23a` (PR SDK #147, arbre identique au témoin CI 47481775412). `SOURCE_REVISION` fait autorité pour les scripts actifs. Le pin nimgraph ne change pas. Qualification Factory sur la PR de migration requise ; les pins M7 ci-dessous sont historiques.

Mandat M7 : pins figés `NimAgentLibrary=2c8972af2daab88616e9e2a824a171e227248229` (tag `v0.3.0`) et `nimgraph=ea802b771f04369fd9227ddc15984e25f15f5a81` (tag `v0.2.2`), lecture seule stricte sous `vendor/`.
- Lot 1 livré (`docs/deliveries/M7_LOT1_PIN_HYGIENE.md`) ; `DefaultGeminiModel` = `gemini-3.8-flash`.
- Lot 2 déduplication : `nf_leases` conservé pour étapes projet (heartbeat + txn) ; `LeaseStore` nimgraph pour DAG ; `BudgetLedger` injecté comme `AccountingSink` ; frontières de reprise consignées — décisions `docs/decisions/2026-12-01-m7-*.md`, reçu `docs/deliveries/M7_LOT2_DEDUP.md`.
- Lot 3 planificateur v2 + lot 4 transfert (série Gemini) consignés ; correctifs moteur + rejoue A : `docs/deliveries/M7_TRANSFER_ENGINE_FIX.md`, `docs/deliveries/M7_TRANSFER_MISSION_A_REPLAY.md` — oracles A+B **PASS** (critère M7 transfert).
- Capacités M0–M6 conservées. Limite connue : `E2E-T1-FA3-006` peut rester `SKIP_BROWSER_MISSING` si le navigateur headless est absent ; clôture `done` moteur peut rester `blocked` malgré oracle vert.
