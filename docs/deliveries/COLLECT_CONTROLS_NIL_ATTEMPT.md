# Correctif SIGSEGV — `collectControls` attempt nil

Date : 2026-12-03  
Branche : `cursor/fix-collectcontrols-nil-attempt-1912`  
Base : `origin/main` @ `d3fabe8` (post #34 / #36 ; #35 non mergé, hors scope)

## Cause

Branche legacy `ssDone` de `collectControls` (`pipeline.nim`) embarquait `"attempt": attempt` avec `attempt = step.result{"provider_attempt"}` **nil** (typed prep `prep_1` done sans `provider_attempt`). Crash à `$` / `writeMachine` (exit 139).

## Correctif

Même garde que la branche `verify.details.controls` : n’ajouter `attempt` que si `attempt != nil` (clé omise sinon).

Audit : seul autre `%*` injectant une variable `attempt` est `verify.nim:305` (`if attempt.isNil: newJObject()`). Aucun autre site à risque.

## Vérifications (0 dépense fournisseur)

```bash
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/project/test_collect_controls_nil_attempt.nim
# typed_prep_done_without_provider_attempt: ok
# legacy_done_with_provider_attempt: ok
# bank_b_status: ok

build/nimfactory_cli_dbg project status \
  --store /tmp/m10_d2_gpt41_bank_20261203T154028Z/tracks/B/project.sqlite \
  --project-id m10d2_gpt41_B
# exit 0 ; controls_executed prep_1 sans clé attempt
```

## Fichiers

- `src/nimfactory/project/pipeline.nim` — garde legacy
- `tests/project/test_collect_controls_nil_attempt.nim` — nil + attempt présent + bank B optionnel
- `scripts/test_wave_b_m1.sh`, `.github/workflows/ci.yml` — câblage CI

## Limites

Ne traite pas le mode tooled global (`stepWantsTooledCoder`) ni la copie cwd vs trees. Coût LLM : 0.
