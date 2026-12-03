# M10 D2 — Campagne payée post-correctif SIGSEGV (#37)

Date : 2026-12-03  
Stamp QA : `docs/qa/m10_d2_paid/20261203T160123Z/`  
Bank hors git : `/tmp/m10_d2_postnil_bank_20261203T160123Z`  
SHA code testé : `680ae378b7cd2ea848598b11cf0bfc384fbcb041` (main — fix `collectControls` nil attempt, PR #37)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81`  
Nim : `2.4.2` · CLI `build/nimfactory_cli` sha256 `c6db6da023c314611af82ccae0e48897b21dc1684bc2ca6e6a90050dcbd5e4d9`  
Point d’entrée : CLI public · `NF_PROJECT_ROUTE=api`  
Fournisseur / modèle : **openai / gpt-4.1** (préflight `/v1/models` OK)  
Référence mission : stamp `20261203T142417Z` (mêmes brief / oracles / holdout / seed / recettes typées — hashes identiques)  
PR #35 (terra) : **pas sur main** au lancement → **pas de passe terra** (optionnelle)

## Critères de succès du fix (#37)

| Critère | Résultat | Preuve |
| :--- | :--- | :--- |
| Pas de SIGSEGV 139 | **OK** A/B/C `sigsegv_or_nil=false` · run_ec=3 (métier) | `tracks/*/receipts/run_crash_probe.json` |
| stdout / reçu run non vide sur B/C | **OK** B 17889 o · C 17313 o | `05_run.json` |
| Offline repro ancien store B | **OK** `project status` ec=0 · JSON ~24 Ko · pas de SIGSEGV | `preflight/offline_status_B_full.json` |
| `synth.py` atteint `cwd` ? | **NON** — présent seulement dans arbres candidats / snapshots | `cwd/` = AGENTS.md+recipe.json ; `artifacts/trees/coder_1/synth.py` |

## Budget enveloppe

| Segment | micro-USD | EUR approx |
| :--- | ---: | ---: |
| Plafond cumulé | 4_000_000 | 4,00 |
| Prior (mini+terra+gpt-4.1) | 193_964 | 0,194 |
| **Cette passe post-#37** | **189_522** | **0,190** |
| Cumul après campagne | 383_486 | 0,383 |
| Reste | ≈ 3_616_514 | ≈ 3,62 |

Ledger : `docs/qa/m10_d2_paid/20261203T160123Z/ledger/ceiling.json`

## Brief gelé (avant dépense)

Mission forme Lot C : produire `synth.py` tel que  
`python3 synth.py <fichier>` émette une ligne `{"words":N,"chars":N}`.  
Gel : `frozen/` + `MANIFEST.txt` (= stamp `20261203T142417Z`). Spend après préflight OK.

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| Préflight clé+réseau | OpenAI `/v1/models` | `with_host_net` + curl | **OK** http=200 · `gpt-4.1` présent | `…/preflight/` |
| Offline fix smoke | store B gpt-4.1 antérieur | `project status` | **OK** pas de SIGSEGV · stdout non vide | `offline_status_B_full.json` |
| Même brief/seed/oracles | bank gelé | copies A/B/C hors git | **OK** hashes = `20261203T142417Z` | `frozen/MANIFEST.txt` |
| Track A json_patch | `coder_mode=json_patch` | create/ask/run | **PASS** oracle+holdout candidat · verdict `revise_equivalent` · **pas** SIGSEGV · reçu non vide | `tracks/A/` |
| Track B tooled+prep | typed recipe + `tooled` | attach/ask/publish/run | **PASS** candidat · verdict `step_ceiling` (post-revise prep) · **pas** SIGSEGV · reçu non vide | `tracks/B/` |
| Track C = B + spécialiste | même base B | idem | **PASS** candidat · spécialiste **0** · `step_ceiling` · **pas** SIGSEGV | `tracks/C/` |
| compare_tracks | observations A/B/C | `project compare_tracks` | **OK** `compared` · `compare-m10-d2-synth-jsonl-postnil` | `tracks/COMPARE/receipts/02_compare.json` |
| `synth.py` → cwd | inspection | — | **NON** (revise / proof_dropped / step_ceiling) | `cwd_has_synth=false` |
| Plafond 4 EUR | ledger | — | **non atteint** (0,383 / 4,00) | `ledger/ceiling.json` |
| Promotion recette | — | — | **non** | pas de seal cwd + pas de décision |

## Coûts ledger (micro-USD, estimated, unique par store)

| Segment | micro-USD | calls | prompt / completion | Notes |
| :--- | ---: | ---: | :--- | :--- |
| A | 84_322 | 5 | 26177 / 4188 | json_patch ; reçu OK |
| B | 55_068 | 5 | 19202 / 2395 | tooled ; **plus de crash** |
| C | 50_132 | 5 | 17242 / 2268 | tooled ; spécialiste 0 |
| **Total passe** | **189_522** | 15 | — | ≪ reste |

## SIGSEGV — statut post-#37

| Track | run exit | SIGSEGV / nil | stdout run | `synth.py` cwd | Oracle candidat |
| :--- | ---: | :---: | :--- | :---: | :--- |
| A | 3 | non | non vide (35299) | non | **PASS** `trees/s1/` |
| B | 3 | non | non vide (17889) | non | **PASS** `trees/coder_1/` |
| C | 3 | non | non vide (17313) | non | **PASS** `trees/coder_1/` |

`controls_executed[].attempt` absent côté prep typé est désormais omis / null JSON (plus de pointeur nil dans `$`).  
Smoke offline sur le store B de `20261203T154028Z` : crash → **status JSON OK**.

## Findings

1. **Fix #37 validé en campagne payée** — B/C ne crashent plus ; reçus run publics non vides.
2. **`synth.py` n’atteint toujours pas `cwd`** — snapshots candidats oui ; revise / `step_ceiling` après `prep_done` laissent le working tree sans livraison scellée (comportement métier distinct du crash).
3. **C sans spécialiste** — non-déclenchement constaté.
4. **Terra non exécuté** — #35 encore ouvert au lancement ; budget suffisant mais hors condition « #35 sur main ».

## Commands (repro)

```bash
git fetch origin main && git checkout 680ae378b7cd2ea848598b11cf0bfc384fbcb041
bash scripts/fetch_sdk.sh   # pins 2c8972af / ea802b77
nim c -d:release -d:ssl --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  -o:build/nimfactory_cli src/nimfactory_cli.nim
# Campagne :
# docs/qa/m10_d2_paid/20261203T160123Z/run_campaign_postnil.sh
# bank : /tmp/m10_d2_postnil_bank_20261203T160123Z (hors git)
```

## Verdict

Correctif SIGSEGV **confirmé** sous gpt-4.1 (A/B/C). Qualification oracle candidat inchangée (favorable B/C) ; livraison `cwd` **non** atteinte. Coût passe ≈ 0,190 EUR · cumul ≈ 0,383 / 4,00 EUR.  
Promotion : **non**. Terra : **reporté** (attente merge #35).
