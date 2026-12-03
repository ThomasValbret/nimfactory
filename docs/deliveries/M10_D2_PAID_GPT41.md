# M10 D2 — Campagne payée A/B/C (gpt-4.1)

Date : 2026-12-03  
Stamp QA : `docs/qa/m10_d2_paid/20261203T154028Z/`  
Bank hors git : `/tmp/m10_d2_gpt41_bank_20261203T154028Z`  
SHA code testé : `64168a097abbf749fe6bf159e3053cbeb561bbea` (main post PR #34)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81`  
Nim : `2.4.2` · CLI `build/nimfactory_cli` sha256 `5218d5bde10e1eac8dd9d5a57513e9d92be4db00e6102c763676fe6514d0f6f1`  
Point d’entrée : CLI public · `NF_PROJECT_ROUTE=api`  
Fournisseur / modèle : **openai / gpt-4.1** (préflight `/v1/models` OK — slug présent)  
Référence mission : stamp `20261203T142417Z` (mêmes oracles / holdout / seed / recettes typées — hashes identiques)  
PR #35 (terra `max_completion_tokens`) : **non utilisé** (non requis pour gpt-4.1)

## Budget enveloppe

| Segment | micro-USD | EUR approx |
| :--- | ---: | ---: |
| Plafond cumulé | 4_000_000 | 4,00 |
| Prior (gpt-4o-mini + terra) | 48_002 | 0,048 |
| **Cette passe gpt-4.1** | **145_962** | **0,146** |
| Cumul après campagne | 193_964 | 0,194 |
| Reste | ≈ 3_806_036 | ≈ 3,81 |

Ledger : `docs/qa/m10_d2_paid/20261203T154028Z/ledger/ceiling.json`

## Brief gelé (avant dépense)

Mission forme Lot C réduite : produire `synth.py` tel que  
`python3 synth.py <fichier>` émette une ligne `{"words":N,"chars":N}` (sample 4/23, holdout 3/14).  
Gel documenté : `frozen/brief.md` + `frozen/MANIFEST.txt` ; spend démarré seulement après préflight OK.

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| Préflight clé+réseau | OpenAI `/v1/models` | `with_host_net` + curl | **OK** http=200 · `gpt-4.1` présent | `…/preflight/` |
| Stop si préflight KO | — | — | n/a (OK) | pas d’inject |
| Même brief/seed/oracles | bank gelé | copies A/B/C hors git | **OK** hashes = stamp `20261203T142417Z` | `frozen/` + bank `/tmp/…` |
| Track A json_patch | envelope `coder_mode=json_patch` | create/ask/run | **FAIL** `revise_equivalent` / verify oracle · pas de `synth.py` cwd | `tracks/A/` · 1er résultat **conservé** · ec=3 · **pas** SIGSEGV |
| Track B tooled+prep | typed recipe + `coder_mode=tooled` | attach/ask/publish/run | **PASS** oracle+holdout sur **arbre candidat** | `tracks/B/` · run **SIGSEGV 139** |
| Track C = B + spécialiste si besoin | même base B | idem | **PASS** candidat ; spécialiste **non déclenché** (`specialist_calls=0`) | `tracks/C/` · **SIGSEGV 139** |
| compare_tracks | observations A/B/C | `project compare_tracks` | **OK** `compared` · receipt `compare-m10-d2-synth-jsonl-gpt41` | `tracks/COMPARE/receipts/02_compare.json` |
| Holdout à l’écart | `holdout/` | oracles après chaque track | B/C **PASS** (candidat) | `oracle_holdout*_candidate.txt` |
| Plafond 4 EUR | ledger cumulé | arrêt si atteint | **non atteint** (0,194 / 4,00) | `ledger/ceiling.json` |
| Promotion recette | — | — | **non proposée** | crash run + A défavorable |

## Coûts ledger (micro-USD, estimated, unique par store)

| Segment | micro-USD | calls | prompt / completion | Notes |
| :--- | ---: | ---: | :--- | :--- |
| A | 21_762 | 3 | 5813 / 1267 | json_patch, verify_failed |
| B | 66_500 | 5 | 21894 / 2839 | tooled ; SIGSEGV post-pass |
| C | 57_700 | 5 | 19582 / 2317 | tooled ; spécialiste 0 ; SIGSEGV |
| **Total passe** | **145_962** | 13 | — | ≪ reste alloué |

## SIGSEGV nil post-pass tooled — reproduction

**Reproduit** sur gpt-4.1 (non corrigé, conformément au mandat).

| Track | run exit | Message stderr | stdout run | `synth.py` cwd | Oracle candidat |
| :--- | ---: | :--- | :--- | :--- | :--- |
| A (json_patch) | 3 | (vide) | non vide | absent | n/a (FAIL) |
| B (tooled) | **139** | `SIGSEGV: Illegal storage access. (Attempt to read from nil?)` + core dump | **vide** | absent | **PASS** `artifacts/trees/coder_1/` |
| C (tooled) | **139** | idem | **vide** | absent | **PASS** idem |

Preuves : `tracks/{B,C}/receipts/run_crash_probe.json` et `05_run.json.stderr`.  
Conséquence : reçu run public vide ; livraison non appliquée dans `cwd` ; qualification oracle = arbre candidat indépendant (même constat que campagnes gpt-4o-mini / terra).

## Findings

1. **SIGSEGV post-succès tooled** — toujours présent sur `64168a0` avec gpt-4.1 ; indépendant du correctif PR #35.
2. **A défavorable conservé** — `revise_equivalent` / vérification oracle interne échouée ; pas de `synth.py` livré.
3. **C sans spécialiste** — non-déclenchement constaté sur mission déterministe (attendu).
4. **Bank hors git** — obligatoire pour éviter pollution `git worktree` parent (leçon stamp `20261203T142417Z`).

## Commands (repro)

```bash
git fetch origin main && git checkout 64168a097abbf749fe6bf159e3053cbeb561bbea
bash scripts/fetch_sdk.sh   # pins 2c8972af / ea802b77
source scripts/env_toolchains.sh
nim c -d:release -d:ssl --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  -o:build/nimfactory_cli src/nimfactory_cli.nim
# Préflight gpt-4.1 puis campagne :
# docs/qa/m10_d2_paid/20261203T154028Z/run_campaign_gpt41.sh
# bank : /tmp/m10_d2_gpt41_bank_20261203T154028Z (hors git)
```

## Verdict

Comparaison honnête **livrée** sous gpt-4.1 : A défavorable ; B/C favorables sur oracle candidat ; C sans spécialiste ; SIGSEGV **reproduit** ; coût passe ≈ 0,146 EUR · cumul ≈ 0,194 / 4,00 EUR.  
**Gain multi-agent non promu** (crash run + pas de décision explicite).  
Campagne payée D2 gpt-4.1 : **exécutée** ; intégration « run public sans crash » : **toujours non qualifiée**.
