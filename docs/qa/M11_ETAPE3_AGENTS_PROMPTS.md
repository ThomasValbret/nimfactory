# M11 Étape 3 — Rôles, contexte et prompts

Date : 2026-12-03  
Base main : `b94fe7f2e419e6ab36e63981d349f3405eca0304` (merge #41)  
Branche : `cursor/m11-etape3-agents-prompts-4028`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 3.2 Prompts (mandat FR + schémas)
- `PlanSystemPrompt` / `ReviseSystemPrompt` / `ImplementSystemPrompt` /
  `ProjectRecoverySystemPrompt` / `TruncationRecoverySystemPrompt` /
  `ProjectCompileRepairSystemPrompt` alignés sur le texte cible M11 §3.2.
- Suppression de l’exemple hardcodé `pair_diff.py` dans les system prompts.
- `TooledCoderSystemPrompt` (FR) + `SpecialistSystemPrompt` exporté.
- `buildTooledSeedPrompt` : sections Tâche / Obligations / Exclusions /
  Base·candidat / Consignes (AGENTS.md) / Vérifications / Preuves / Échec ;
  obligations nominatives ; `files_likely` non dumpé (discovery-first).
- `runTooledCoderStep` injecte AGENTS.md, base/candidat, exclusions, plafond.

### 3.1 (partiel)
- Briefing codeur versionné via seed sections + AGENTS excerpt.
- Spécialiste RO : prompt mandat ; construction uniquement sur ambiguïté
  (existant) inchangée.

## Tableau tests

| ID | Scénario | Résultat |
| :--- | :--- | :--- |
| E3-PLAN | phrases mandat + pas de pair_diff | VERT |
| E3-SEED | sections seed + obligation / pas files_likely | VERT |
| E3-SPEC | SpecialistSystemPrompt | VERT |
| E3-LOTB | régression tooled coder (seed + policy) | à CI |

## Commandes

```bash
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_m11_etape3_prompts.nim
nim c -r … tests/project/test_m10_lotb_tooled_coder.nim
```

## Fix CI mock matchers (post-#42 rouge)
- Cause: `ask_plan` system prompt §3.2 ne matchait plus
  `planificateur NimFactory pour un petit projet` → HTTP 500
  `mock_openai_server: no rule matched` (`tests/f16/test_cli.nim`).
- Correctif: ancres mock → `Tu proposes un plan…` / `Tu révises…` /
  `Réalise cette étape…` (+ recovery/specialist/tooled) dans tests +
  `tests/e2e/lib/mock_llm.nim` ; `ensureCliBinary` rebuild si
  `plan_context.nim` change.
- Rejeu local: `test_cli` → ok.
- Truncation: motif stable `output_truncated` réintroduit dans
  `TruncationRecoverySystemPrompt` (Wave B / `test_truncation_noop_recovery`).
- E2E self-test: `defaultRoleResponses` gardait l’ancre `planificateur`
  seule → fallback 64 tokens sans `steps`. Ajout des ancres §3.2
  (`Tu proposes un plan`, `Tu révises…`, `Réalise cette étape…`,
  `refusée avant écriture`, `output_truncated`) en conservant les
  mots-clés legacy. `build/run_e2e --self-test --json` → ok.
- E2E T3/T4: le prompt plan contient `réalisation` ; les role_map
  `planificateur`/`réalisation` et `en révision de plan` renvoyaient
  un changeset / défaut. Remap fixtures + suites vers préfixes §3.2 ;
  `selectResponse` priorise (1) ancres plan/revise/recovery exclusives,
  (2) règles `Étape:…`, (3) plus long match restant. Rejeu local :
  self-test + cas CI rouges + demo_tasks → PASS.

## Limites → étape 4+
- Capture HTTP réelle des 4 recovery prompts = à durcir en campagne scriptée.
- Budget ledger unifié / reprise session = étape 4.
- Studio Chromium = étape 5.
