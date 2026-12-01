# Livraison M8 Lot B — Superviseur

Date : 2026-12-01  
Branche : `cursor/m8-lotB-supervisor`  
PR : [#21](https://github.com/ThomasValbret/nimfactory/pull/21) **MERGED**  
Merge SHA : `9220813423d64b8c3e8567e7ed49f362f6d94f2c`  
Base rebase : `6965ce0` (Lot D)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, `vendor/` porcelain vide — non contourné)

## Objectif

Reconnaître un objectif global déjà prouvé (`ObjectiveContract`) sans voie rapide :
`SupervisorVerdict.objective_met` exige des contrôles **exécutés** sur l’arbre tip.
Couvre le défaut Mission B (sur-livraison puis `apply_failed`/`identical`) et relaie
`truncated_output` vers la taxonomie ReflectionLoop (dimensionnement = lot C).

## Code

| Zone | Changement |
| :--- | :--- |
| `project/supervisor.nim` | Module pur : `SupervisorVerdict`, taxonomie ReflectionLoop, `evaluateObjectiveOnTree`, `superviseAfterStep` / `BeforeFailure` / `BeforeClosure`, `relayTruncatedOutput`, gardes couverture / dépendances / refuses durs |
| `project/pipeline.nim` | Points d’appel après étape (event), avant `apply_failed`/`verify_failed`/blocked run, avant clôture ; scellage `applySupervisorObjectiveMet` + events |
| `tests/project/test_supervisor.nim` | Vecteurs Mission B shape, anti-équivalence, bornes réflexion, relais truncated_output, T1/T2/T3 |
| `tests/fixtures/supervisor/` | Plan + ChangeSets sur-livraison / identical (forme Mission B) |
| CI / `scripts/test_wave_b_m1.sh` | Inclut `test_supervisor` |

## Preuve avant `done`

- Aucune voie rapide : `objective_met` appelle `verifyStepCriteria` sur les checks du contrat.
- Garde anti-contrat faible : on ne scelle pas si des critères d’étapes pending restent hors du contrat.
- Garde dépendances : pas de scellage si une étape ouverte a des `depends_on` non satisfaites ; `blocked` / `unsafe_target` restent des refuses durs.
- Clôture idle : pas de re-exécution superviseur sur tip accepté (évite binaires nim/go qui cassent la fraîcheur de preuve) — `tryMarkDone` reste le gate.
- Après étape : event `supervisor.objective_met` possible ; scellage des pending reporté à `before_failure` / `before_closure` (préserve le vecteur noop M7).
- Témoins T1/T2/T3 : **GREEN**.

## Events

| Kind | Quand |
| :--- | :--- |
| `supervisor.objective_met` | Contrats exécutés OK (après étape détecté, ou scellage avant échec/clôture) |
| `supervisor.needs_reflection` | Taxonomie (ex. `truncated_output`) vers ReflectionLoop |
| `supervisor.diagnostic` | Observation sans action (contrat absent / gap) |

## Tests / réqualif offline (sorties réelles)

| Commande | Statut |
| :--- | :---: |
| `tests/project/test_supervisor.nim` | **OK** |
| `tests/project/test_truncation_noop_recovery.nim` | **OK** |
| `tests/project/test_reflection_loop.nim` | **OK** |
| `tests/project/test_objective_pipeline.nim` | **OK** |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |
| E2E replay post-rebase (`T2-FA1-004`, `T4-FA1-001`, `T4-FA1-002`, `T4-FA2-005`) | **PASS** (4/4) |
| CI #21 `contracts-purity` + `offline-suites` | **SUCCESS** |

## Gel live A/B (post-merge)

Construit depuis `9220813` (0 inject, oracles externes sous `/tmp/m7_transfer/eval/`).

| Artefact | SHA-256 |
| :--- | :--- |
| `/tmp/m7_transfer/gel/nimfactory_cli` | `e800886cfdf1310d8eeea210eec4e8a04cc379e5b77a096d457a31237d33e21a` |
| `/tmp/m7_transfer/gel/nimfactory-studio` | `0730d75a4de1951328ecff0842c034c168d8d14df9a761b32779f6a990575373` |

Identité gel : `docs/qa/m7_transfer/IDENTITY_M8_LOTB.txt` / `FINGERPRINTS_M8_LOTB.txt`.  
Modèle : `gemini-3.8-flash` (`NIMFACTORY_MODEL`, clé `GEMINI_API_KEY` secrets Cloud Agent).

Commande :

```bash
export NIMFACTORY_MODEL=gemini-3.8-flash NIMFACTORY_ALLOW_NETWORK=1
# gel déjà empreinté sous /tmp/m7_transfer/gel/
bash scripts/m7_transfer_run.sh
```

Journal primaire : `/tmp/m7_transfer/logs/20261201T202706Z/`.

## Rejeu live kit M7 A/B — sorties réelles

| Mission | CLI | Oracle externe | Notes superviseur |
| :--- | :---: | :---: | :--- |
| A `pair_diff` (cwd vide) | `rc=3` `revise_equivalent` | **FAIL** (`readme_present` seul) | `program_runs` / `stdout_exact_4_3_1` **OK** (`4 3 1`) ; arbres step-1..3 livrés ; events `supervisor.diagnostic` (objectif unmet — **pas** de faux seal) |
| B `formal_greeting` (seed) | `rc=0` **`done`** | **PASS** | `supervisor.needs_reflection` (`truncated_output` step-1) puis `supervisor.objective_met` (step-1, step-2) ; `accepted_tree_hash=54c50329332a5cd979775f7ce510e98f00d7fc9c15e98d1dfab6720f7fcf81bc` |

Coûts estimés (ledger run) :

| Mission | calls | total_tokens | cost_microusd |
| :--- | ---: | ---: | ---: |
| A | 16 | 49137 | 57755 |
| B | 7 | 18743 | 20280 |

Reprises A (même gel, 0 inject) :

- `20261201T203342Z_mission_a_replay` : `model_failed` Gemini `thought_signature` manquant (outil `grep_sources`) — pas d’arbre.
- `20261201T203517Z_mission_a_replay2` : `plan_failed` / `empty_plan`.
- `20261201T203610Z_mission_a_resume` : réflexion épuisée sur step-4 README ; oracle inchangé (README absent).

Index : `docs/qa/m7_transfer/logs_index/m8_lotb_live.txt`.

## Limites

- Mission A live : oracle non vert uniquement sur `README.md` ; le moteur reste bloqué en `revise_equivalent` / réflexion épuisée sur l’étape README (pas un faux `done`).
- Reprises A limitées par erreur fournisseur `thought_signature` et plan vide — hors périmètre Lot B.
- `verifyGenericProgram` n’émet qu’un contrôle `file_exists:*` nommé : les contrats superviseur doivent aligner les tokens sur les noms réellement exécutés.
- Dimensionnement d’étape / budget sortie effectif = **lot C**.

## Suite

Lot C — bornage plan / `truncated_output` → révision bornée (`M8_LOTC_STEP_SIZING.md`) ;  
Lot E — RoleBinding ; Lot F — mission inconnue + campagne live élargie.
