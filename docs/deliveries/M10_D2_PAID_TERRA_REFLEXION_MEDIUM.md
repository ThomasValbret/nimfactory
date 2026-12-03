# M10 D2 — Relance payée « terra reflexion medium »

Date : 2026-12-03  
Stamp QA : `docs/qa/m10_d2_paid/20261203T152723Z/`  
Stamp échec préalable (max_tokens) : `docs/qa/m10_d2_paid/20261203T152500Z/`  
SHA `main` de base : `64168a097abbf749fe6bf159e3053cbeb561bbea` (post-merge #34)  
Correctif local : `src/nimfactory/adapters/nimagent/broker_adapter.nim` (`useMaxCompletionTokens` gpt-5/gpt-6 + `NIMFACTORY_REASONING_EFFORT`)  
CLI : `build/nimfactory_cli_terra`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim `2.4.2`  
Point d’entrée : CLI public · `NF_PROJECT_ROUTE=api`  
Bank : `/tmp/m10_d2_terra_bank_20261203T152723Z` (hors git)

## Résolution modèle

| Demande | Résolution |
| :--- | :--- |
| « terra reflexion medium » | OpenAI **`gpt-6.1-terra`** + reasoning effort **`medium`** |
| Preuve slug | `/v1/models` http 200 contient `gpt-6.1-terra` · probe chat `reasoning_effort=medium` → PONG |
| Binding | `NIMFACTORY_PROVIDER=openai` · `NIMFACTORY_MODEL=gpt-6.1-terra` · `NIMFACTORY_REASONING_EFFORT=medium` |
| Note | « reflexion » = reasoning ; effort medium = défaut documenté Terra |

## Brief / oracles

Même brief gelé / oracles / holdout que `20261203T142417Z` (synth JSON Lines `words`/`chars` 4/23 et holdout 14).  
Pas d’inject. Préflight clé+réseau OK avant dépense terra utile.

## Tableau de qualification

| Critère | Résultat | Preuve |
| :--- | :--- | :--- |
| Préflight modèle | **OK** | `…/preflight/` + probe |
| Passe 152500Z (sans fix) | A `model_failed` `max_tokens` ; B/C SIGSEGV ; 0 µUSD terra | `20261203T152500Z/` |
| Fix broker max_completion | **appliqué localement** | `broker_adapter.nim` |
| Track A json_patch | **FAIL** `step_ceiling` (5 appels terra) | `tracks/A/` |
| Track B tooled+prep | **FAIL** SIGSEGV 139 run vide (0 synth) | `tracks/B/receipts/05_run.json.stderr` |
| Track C = B + spécialiste | **FAIL** SIGSEGV 139 ; spécialiste non atteint | `tracks/C/` |
| compare_tracks | **OK** `compared` | `tracks/COMPARE/receipts/02_compare.json` |
| Promotion | **non** | résultat défavorable |

## Coûts (micro-USD)

Plafond enveloppe cumulée **4,00 EUR**. Pricing factory sans `gpt-6.1-terra` → estimation list OpenAI **$1 / $5** / 1M tokens.

| Segment | µUSD | Notes |
| :--- | ---: | :--- |
| Prior gpt-4o-mini (#34) | 16806 | campagne précédente |
| Probe préflight terra | 37 | chat PONG |
| A terra (11429p+3946c) | 31159 | estimated_list_price |
| B / C | 0 | crash avant spend utile |
| **Cumulé** | **48002** | ≈ **0,048 EUR** ≪ 4,00 |

## Findings

1. **Binding Terra exige `max_completion_tokens`** — sans fix broker, ask/run HTTP 400. Correctif minimal livré sur cette PR.
2. **Tooled run SIGSEGV (nil)** — reproduite B/C sous terra (comme sous gpt-4o-mini) ; reçu run vide ; pas de candidat `synth.py`.
3. **A json_patch** — modèle joignable après fix, mais plafond d’étapes / verify incomplete ; oracle `FAIL missing synth.py` (1er résultat conservé).
4. Pas de promotion de recette.

## Verdict

Relance terra **exécutée** sous plafond. Comparaison honnête : A défavorable (exécuté) ; B/C non qualifiés (crash runtime) ; compare public OK. Gain multi-agent **non démontré** sur cette relance.
