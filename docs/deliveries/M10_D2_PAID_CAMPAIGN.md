# M10 D2 — Campagne payée A/B/C (fournisseur réel)

Date : 2026-12-03  
Stamp QA : `docs/qa/m10_d2_paid/20261203T142417Z/`  
SHA code testé : `38eed22e3d1717e23238b1c851ee5e8f4551bf1e` (main post Lot D / PR #33)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` (v0.3.0) / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` (v0.2.2)  
Nim : `2.4.2`  
Point d’entrée : CLI public `build/nimfactory_cli` · `NF_PROJECT_ROUTE=api`  
Plafond mandat : **4,00 EUR** · dépense ledger mesurée : **≈ 0,0168 EUR** (`16806` micro-USD, 1 EUR≡1 USD conservateur)  
Fournisseur : **openai / gpt-4o-mini** (clé Gemini absente sur l’hôte ; binding M6 Gemini non utilisable — pas d’inject de substitution)

## Brief gelé (adapté sous 4 EUR)

Mission forme Lot C (CLI synthèse JSON) réduite : produire `synth.py` tel que  
`python3 synth.py <fichier>` émette une ligne `{"words":N,"chars":N}`.  
Oracles externes hors arbre : `eval/oracle_synth.py` + holdout apparié `holdout/oracle_synth_holdout.py`.  
Correction avant reprise B/C : `chars` attendus 23 / 14 (comptage exact du sample).

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| Préflight clé+réseau | OpenAI models | `with_host_net` + curl `/v1/models` | **OK** http=200 | `…/preflight/` |
| Stop si préflight KO | — | — | n/a (OK) | pas d’inject |
| Même brief/seed/oracles/plafonds | bank gelé | copies A/B/C | **OK** | `frozen/` + `seed/` |
| Track A historique json_patch | envelope `coder_mode=json_patch` | `project ask` + `run` | **FAIL** `step_ceiling` / pas de `synth.py` | `tracks/A/` · 1er résultat **conservé** |
| Track B tooled+prep | typed recipe + `coder_mode=tooled` | attach/ask/publish/run | **PASS** oracle+holdout sur arbre candidat (3 fichiers) | `tracks/B/` · run **SIGSEGV 139** après pass |
| Track C = B + spécialiste si besoin | même base B | idem | **PASS** ; spécialiste **non déclenché** | `tracks/C/` · `specialist_calls=0` |
| compare_tracks public | envelope observations | `project compare-tracks` | **OK** `compared` | `tracks/COMPARE/receipts/02_compare.json` · `compare-m10-d2-synth-jsonl` |
| Holdout à l’écart | `holdout/` | oracles après chaque track | B/C **PASS** | `oracle_holdout*.txt` |
| Plafond 4 EUR | ledger | arrêt si atteint | **non atteint** (0,0168 / 4,00) | `ledger/ceiling.json` |
| Promotion recette | — | — | **non proposée** | crash run + A défavorable ; pas de décision explicite |

## Coûts ledger (micro-USD, estimated)

| Segment | micro-USD | Notes |
| :--- | ---: | :--- |
| A (1er résultat) | 4309 | json_patch, verify_failed |
| B_v1 (pollué/tué) | 909 | git parent → 1334 fichiers ; tué ; **non commité** |
| B_v2 (hors git) | 5816 | oracle PASS candidat ; CLI SIGSEGV |
| C | 5772 | oracle PASS candidat ; spécialiste 0 ; CLI SIGSEGV |
| **Total** | **16806** | ≪ 4e6 plafond |

## Findings bloquants produit

1. **Pollution git parent** — si `cwd` est imbriqué dans un dépôt git non lié (ici worktree factory), `git worktree add` (coder tooled) clone l’HEAD factory dans le candidat (B_v1 : 1334 fichiers). Contournement campagne : bank sous `/tmp/m10_d2_paid_bank_…` hors git.
2. **SIGSEGV post-succès** — après pass codeur tooled, `nimfactory_cli project run` se termine `139` (« Attempt to read from nil? ») ; reçu run vide ; `synth.py` présent dans `artifacts/trees/coder_1/` mais **non** appliqué dans `cwd`. Qualification oracle = arbre candidat indépendant.
3. **Spécialiste C** — non déclenché sur mission déterministe (attendu) ; non-déclenchement **constaté**.

## Commands (repro)

```bash
git fetch origin main && git checkout 38eed22e3d1717e23238b1c851ee5e8f4551bf1e
bash scripts/fetch_sdk.sh   # pins 2c8972af / ea802b77
source scripts/env_toolchains.sh  # Nim 2.4.2
nim c -d:release -d:ssl --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  -o:build/nimfactory_cli src/nimfactory_cli.nim
# Préflight puis campagne : voir docs/qa/m10_d2_paid/20261203T142417Z/run_campaign.sh
# et /tmp/m10_d2_paid_bank_20261203T142417Z/run_bc_outside_git.sh (hors git)
```

## Verdict campagne

Comparaison honnête **livrée** : A défavorable conservé ; B et C favorables sur oracle candidat ; C sans spécialiste ; coût ≪ plafond.  
**Gain multi-agent non promu** (crash run + défaut git parent + pas de décision explicite).  
Campagne payée D2 : **exécutée** ; intégration « run public sans crash / sans pollution git » : **non qualifiée**.
