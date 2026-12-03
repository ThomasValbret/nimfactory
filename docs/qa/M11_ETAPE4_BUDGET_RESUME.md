# M11 Étape 4 — Budget ledger unifié & reprise

Date : 2026-12-03  
Base main : `3b790d3429235bc67c76d4646f188db1d3f6050a` (merge #42)  
Branche : `cursor/m11-etape4-budget-resume-4028`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 4.1 Même budget partout
- `openProjectBudgetLedger` / `budgetProjection` sous `{storeDir}/budgets/{projectId}`.
- `withRequestCheckPorts` ouvre le ledger durable pour CLI + Studio worker (réouverture après `budgetLedger=nil` cross-thread).
- Spécialiste reçoit `budgetLedger` + `budgetScope` parent (`default/{project}/specialist/{step}`).
- Attempt IDs plan liés : `{commandId}:{role}:{seq}:{µs}` (+ retry si collision settled).
- Broker : `maxRetries=0` quand un ledger est actif → chaque POST physique = nouvelle réserve.
- Projection CLI/status via ledger ; Studio snapshot via `attachBudgetProjection` sous `cast(gcsafe)` (pas dans `readProjectView` async).
- Settle idempotent ; `markUnknown` conserve l’incertitude ; relecture reçu ≠ nouveau débit.

### 4.2 Attribution & session
- `tooled_candidate.session_continuity` : `none|fresh` (jamais `reopened` sans API SDK).
- `resume_kind` = récupération de tentative / candidat ; session SDK toujours neuve → pas de faux resume.
- `confirmed_effects[]` sur l’identité candidat après écritures confirmées.
- Status expose `tooled_candidate`, `session_continuity`, `effect_status`.

## Tableau tests

| ID | Scénario | Résultat |
| :--- | :--- | :--- |
| E4-COMPOSE | `withRequestCheckPorts` ouvre ledger partagé | VERT |
| E4-CEIL | max_sends=1 bloque le prochain envoi | VERT |
| E4-REPLAY | settle idempotent + reopen | VERT |
| E4-UNKNOWN | markUnknown sans zéro silencieux | VERT |
| E4-SPEC | spend spécialiste sous scope parent | VERT |
| E4-SESSION | resume_kind ⇒ session_continuity=fresh | VERT |
| E4-STATUS | status + view exposent budget | VERT |

## Commandes

```bash
export PATH=/root/.nimble/nimbinaries/nim-2.4.2/bin:$PATH
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m11_etape4_budget_resume.nim
```

## Limites restantes
- Pas de restore de session NimAgent (pin sans API) — explicitement `fresh`.
- Pause/abort mid-flight → cancel AgentHandle : partiel (leases existants) ; câblage live abort → étape 5.
- Compteurs first-class tokens/tool-effects dans le ledger : usage settle + usage_by_role ; agrégation ledger à durcir.
- Chromium Studio clics budget strip → étape 5.
