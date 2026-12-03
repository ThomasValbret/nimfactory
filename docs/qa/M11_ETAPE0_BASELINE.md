# M11 Étape 0 — Baseline post-M10 (offline)

Date : 2026-12-03  
Tip testé : `6cf481724d8f9d909ab28f8f76109c4e2e312c19` (`origin/main` = #38 post-nil + #35 terra + #37 collectControls)  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Worktree : `/tmp/nimfactory-m11-post-m10-4028` · branche `cursor/m11-etape0-baseline-4028`  
Banc jetable : `/tmp/m11-e0-bench-20261203T171800Z`  
Scénario synth gelé : stamp `docs/qa/m10_d2_paid/20261203T160123Z/frozen/` (+ copie banc)

## Binaires

| Binaire | sha256 |
| :--- | :--- |
| `build/nimfactory_cli` | `528c198759a001f2179a0dfe7afd3cd5dd2b1691a4d3483285cbfa0d83e22977` |
| `build/nimfactory-studio` | `438bb210f10adf65318aba15e74f845b799ffeb126727a09dbd6cd8670c67999` |

Commandes : `bash scripts/fetch_sdk.sh` (sources GitHub pins) · `nim e scripts/build_studio.nims` · `nim c -d:release … src/nimfactory_cli.nim`

## Tableau suites

| ID | Interface | Scénario | Attendu rouge | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- | :--- |
| E0-CC | UT `test_collect_controls_nil_attempt` | nil `provider_attempt` + bank B status | — | **VERT** rc=0 | `…/logs/test_collect_controls_nil_attempt.log` |
| E0-M10A | UT `test_m10_lota_delivery` | A1 obligations + CSV receipt | — | **VERT** | `…/logs/test_m10_lota_delivery.log` |
| E0-M10B | UT `test_m10_lotb_tooled_coder` | B1–B3 tooled | — | **VERT** | `…/logs/test_m10_lotb_tooled_coder.log` |
| E0-M10C | UT `test_m10_lotc_typed_workflow` | workflow typé | — | **VERT** | `…/logs/test_m10_lotc_typed_workflow.log` |
| E0-M10D | UT `test_m10_lotd_product_catalog` | D1/D2 | — | **VERT** | `…/logs/test_m10_lotd_product_catalog.log` |
| E0-ST-A/C/D | Studio M10 | HTTP / projection (Chromium soft-skip) | — | **VERT** | `…/logs/test_m10_lot*_studio.log` |
| E0-T123 | `test_witnesses_t1_t2_t3` | témoins T1/T2/T3 | — | **VERT** `WITNESSES_GREEN` | `…/logs/test_witnesses_t1_t2_t3.log` |
| E0-CSV | M10 A1 `a1_csv_coder_mode_receipt` | CSV motif + mode codeur | — | **VERT** (dans M10A) | idem M10A |
| E0-CSV-SH | `e2e_project_cli_journey` / `e2e_project_run` | scripts shell inject | flags CLI | **ROUGE stale** : `--inject` / `--inject-dir` / `route inject` absents du CLI actuel | `…/logs/e2e_csv_cli_journey.log` |
| E0-REG | `test_project_run_regressions` | suite complète | L~870 | **ROUGE** à `equivalentRunKeepsAcceptedStep` | verdict observé `model_failed` |
| E0-REV | `scripts/repro_revise_equivalent_model_failed.nim` | isolement L870 | `model_failed` | **VERT** antériorité confirmée | `…/logs/repro_revise_equivalent_model_failed.log` |
| E0-SYNTH | inspection stamp post-#37 | cwd vs `trees/*/synth.py` | gap connu | **confirmé** A/B/C : cwd sans `synth.py`, trees avec | `…/results/frozen_synth_cwd_vs_candidate.txt` |

## `revise_equivalent` vs `model_failed` (L~870)

- Assertion : `stopped.verdict == "revise_equivalent"`.
- Observé : `model_failed` (HTTP 500 mock « no rule matched » après auto-revise qui **accepte** un plan v3 faute d’empreinte divergée critères localisés).
- Reproducteur : `scripts/repro_revise_equivalent_model_failed.nim` → `ANTERIORITY_CONFIRMED`.
- Statut M11-E0 : **isolé, non corrigé** (hors livraison auto 1–2). Correctif ultérieur possible si le trajet historique doit rester vert.

## Gap livraison (entrée étapes 1–2)

Stamp `20261203T160123Z` (offline) :

| Track | cwd `synth.py` | trees | Verdict run |
| :--- | :---: | :--- | :--- |
| A | non | `s1` oui | `revise_equivalent` |
| B | non | `coder_1`/`verify_1` oui | `step_ceiling` |
| C | non | `coder_1`/`verify_1` oui | `step_ceiling` |

Livraison locale Lot D = inspect → preview → accept → `deliverLocalTree` **explicite**. Aucun branchement auto depuis `projectRun` vers `cwd` quand un candidat vérifié existe mais que le run s’arrête en revise / plafond.

## Coûts

Zéro appel payant (offline). Enveloppe restante ~3,62 EUR inchangée.

## Doublures / limites

- Studio Chromium soft-skip (pas de Playwright ici) ; témoins HTTP Studio OK.
- Scripts CSV shell historiques non alignés CLI (à traiter ou retirer en étape ultérieure).
- `nimble build` échoue sur résolution paquet `nimagent` ; compilation directe `nim c` + `build_studio.nims` OK.
