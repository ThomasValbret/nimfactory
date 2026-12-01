# Livraison M8 Lot F — Qualification de transfert

Date : 2026-12-01  
Branche : `cursor/m8-lotF-transfer`  
Base tip : `b51e4d14b8dcfbe6be3cf4048ed243e0ecd09c9a` (Lots 0–E mergés, tip ~`b51e4d1`)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` (`vendor/` RO, porcelain vide)  
Fournisseur : **Gemini** `gemini-3.8-flash` (`NIMFACTORY_MODEL`)  
Inject / reprise assistée : **aucun**  
Tag `v0.2.0` : **propriétaire uniquement** — SHA candidat à noter ci-dessous (ne pas taguer ici).

## 1. Gel avant série

| Artefact | sha256 |
| :--- | :--- |
| CLI `/tmp/m8_transfer/gel/nimfactory_cli` | `e49848f898b9702d1a1194687a4829f9009d932a4f9352aac82ecad7a7f793d3` |
| Studio `/tmp/m8_transfer/gel/nimfactory-studio` | `bf83ee20cdd2d528f297e9cb5229a82a3d55e4ec9f9db2e2255600cac4e3a40c` |

Identité : `docs/qa/m7_transfer/IDENTITY_M8_LOTF.txt` / `FINGERPRINTS_M8_LOTF.txt`  
Précontrôle : empreinte CLI == `FINGERPRINTS.txt` du gel (**OK**).  
Oracles externes (hors cwd builder) : `/tmp/m8_transfer/eval/mission_{a,b,c}/`  
Précontrôles : A/C échouent sur cwd vide ; B échoue sur seed (`formal_greeting` absent, stdout `hi Ada`).

```bash
export PATH="$HOME/.cache/toolchains/nim-2.4.2/bin:$PATH"
export NF_TOOLCHAIN_ROOT="$HOME/.cache/toolchains"
export TRANSFER_ROOT=/tmp/m8_transfer
export NIMFACTORY_MODEL=gemini-3.8-flash
export NIMFACTORY_ALLOW_NETWORK=1
bash scripts/m8_transfer_run.sh
bash scripts/m8_transfer_human_gate.sh
```

Journaux : `/tmp/m8_transfer/logs/20261201T221119Z/` (A/B/C) · `/tmp/m8_transfer/logs/20261201T221857Z_human_gate/`  
Index : `docs/qa/m8_transfer/logs_index/m8_lotf_live.txt`

## 2. Rejeu M7 Mission A — `pair_diff` (cwd vide)

| Champ | Valeur |
| :--- | :--- |
| `command_id` | `m8-transfer-mission_a-20261201T221119Z` |
| CLI exit | `3` |
| Verdict moteur | `blocked` — `control file_exists:README.md obligatory but absent from execution` |
| Plan | 3 étapes (`step-1-cli`, `step-2-tests`, `step-3-readme`) toutes `done` |
| Boucle troncature | **absente** (0 `truncated_output` / 0 `revise_equivalent` ; 4 appels bornés) |
| `accepted_tree_hash` | `48b73f3c1bca3f246fb8a8f381236a1d0f36d9866f79b758c7760cb2090deea5` |
| Appels API | 4 · jetons totaux `15339` |
| Coût | **`20325` micro-USD** |
| Oracle indépendant | **PASS** (`4 3 1`, README + tests présents) |

## 3. Rejeu M7 Mission B — `formal_greeting` (dépôt existant)

| Champ | Valeur |
| :--- | :--- |
| `command_id` | `m8-transfer-mission_b-20261201T221119Z` |
| CLI exit | `3` |
| Verdict moteur | `blocked` — `control file_exists:main.py obligatory but absent from execution` |
| Superviseur | event `supervisor.objective_met` après step_1 (checks exécutés OK sur tip step_1) |
| Étapes | `step_1_greet`/`step_2_main` **done** |
| `accepted_tree_hash` | `730c8883214d0e7f3294a35a3bf0e6c46c5dd355d3e2f665fcd5c16ef6c86de2` |
| Appels API | 3 · jetons totaux `8094` |
| Coût | **`9363` micro-USD** |
| Oracle indépendant | **PASS** (`Hello, Ada!`, arbre entier) |
| `done` / `ok=true` / `objective_met` scellé | **non** (limite fraîcheur contrôles historiques / `tryMarkDone` — non assouplie) |

Attendu Lot F « B done ok=true objective_met » : **non atteint** sur ce gel ; oracle + event superviseur verts, clôture transactionnelle encore bloquée.

## 4. Mission C — inconnue multi-fichiers JS (`line_merge`, cwd vide)

Oracles écrits **avant** la série sous `docs/qa/m8_transfer/oracles/mission_c/` (copie runtime `/tmp/m8_transfer/eval/mission_c/`).

| Champ | Valeur |
| :--- | :--- |
| `command_id` | `m8-transfer-mission_c-20261201T221119Z` |
| Langage | Node.js stdlib, multi-fichiers |
| CLI exit | `3` |
| Verdict moteur | `revise_equivalent` (échec step4 README / verify) |
| Arbre tip | `lib/compare.js` + `line_merge.js` + `test/compare.test.js` (README absent) |
| `accepted_tree_hash` | `e32efcab95a7b351ebfcafc9e3e9db02db6e2670a2458dac395f6aaec0464df8` |
| Appels API | 6 · jetons totaux `22317` |
| Coût | **`29439` micro-USD** |
| Noyau fonctionnel | stdout exact **`3 2 1`** sur tip |
| Oracle indépendant | **FAIL** (seul `readme_present` rouge) |

## 5. Mission C + porte humaine (Lot D) — chemin profond

| Étape | Résultat |
| :--- | :--- |
| `project run --pause-after-step` | `paused_after_step` · porte `step-1-core-lib` |
| `approve-step` | `step_approved` · `new_api_calls=0` |
| `resume --execute` | poursuit steps 2–3 ; fin `lease_conflict` (`lease_expired`) |
| `usage_by_task.ask_plan.calls` | **1 avant = 1 après** |
| `plan_cost_doubled` | **false** |
| Coût cumulé run | **`22545` micro-USD** · 5 appels |
| Oracle tip | FAIL README ; stdout cœur `3 2 1` OK |

Preuve demandée : chemin profond Studio/CLI sans double facturation plan — **atteinte**.  
Limite restante : expiration de lease sur reprise multi-étapes longues (non assouplie). Harness : `scripts/m8_transfer_human_gate.sh` passe désormais `--artifact-dir` / `--worktree` au resume.

## 6. Coût par tâche livrée (Lot E — `usage_by_task`)

### Série A/B/C (`20261201T221119Z`)

| Mission | Tâche | cost_microusd | calls |
| :--- | :--- | ---: | ---: |
| A | `ask_plan` | 3213 | 1 |
| A | `step-1-cli` | 4506 | 1 |
| A | `step-2-tests` | 7299 | 1 |
| A | `step-3-readme` | 5307 | 1 |
| A | **Σ** | **20325** | **4** |
| B | `ask_plan` | 2816 | 1 |
| B | `step_1_greet` | 2980 | 1 |
| B | `step_2_main` | 3567 | 1 |
| B | **Σ** | **9363** | **3** |
| C | `ask_plan` | 3810 | 1 |
| C | `step1_cli_entrypoint` | 4470 | 1 |
| C | `step2_lib_module` | 5104 | 1 |
| C | `step3_tests` | 5451 | 1 |
| C | `step4_readme` | 4603 | 1 |
| C | `revise` | 6001 | 1 |
| C | **Σ** | **29439** | **6** |

### Porte humaine

| Phase | ask_plan cost | Σ run |
| :--- | ---: | ---: |
| pause | 3919 (calls=1) | 8423 |
| approve | 3919 inchangé | 8423 |
| resume fin | 3919 (calls=1) | 22545 |

## 7. Comparaison M7 / M8

| Essai | Gel / modèle | Mission | Oracle | Moteur | Coût |
| :--- | :--- | :--- | :---: | :--- | ---: |
| M7 lot4 A initial | `8632349d…` gemini | pair_diff | FAIL (pas d’arbre) | `output_truncated` | 6102 |
| M7 rejoue A | `eaa6880…` | pair_diff | **PASS** | blocked contrôles hist. | (reçu M7) |
| M7 lot4 B | même gel | formal_greeting | **PASS** | `apply_failed` step-2 | 8616 |
| M8 Lot B live A | `e800886c…` | pair_diff | FAIL README | `revise_equivalent` | 57755 |
| M8 Lot B live B | même | formal_greeting | **PASS** | **`done`** | 20280 |
| **M8 Lot F A** | `e49848f8…` tip `b51e4d1` | pair_diff | **PASS** | blocked fraîcheur | **20325** |
| **M8 Lot F B** | même | formal_greeting | **PASS** | blocked fraîcheur (≠ done) | **9363** |
| **M8 Lot F C** | même | line_merge JS | FAIL README | `revise_equivalent` | **29439** |
| **M8 Lot F C+gate** | même | line_merge JS | FAIL README | deep path OK ; lease_expired | **22545** |

Écarts notables vs M7 : plus de boucle de troncature illimitée sur A ; superviseur émet `objective_met` sur B mais `tryMarkDone` reste le goulot ; mission JS inconnue livre le contrat stdout sans README.

## 8. Verdict oracles

| Mission | Oracle | Verdict |
| :--- | :---: | :--- |
| A `pair_diff` | `oracle_assert.py` | **PASS** |
| B `formal_greeting` | `oracle_assert.py` | **PASS** |
| C `line_merge` JS | `oracle_assert.py` | **FAIL** (`readme_present`) |
| C + porte | même | **FAIL** (`readme_present`) ; cœur `3 2 1` OK |

## 9. Limites restantes (non assouplies)

1. Clôture `done` / `ok=true` malgré oracle vert et `supervisor.objective_met` — contrôles historiques obligatoires absents de l’exécution tip (`tryMarkDone`).
2. Mission inconnue JS : README souvent laissé pending ; réflexion peut finir en `revise_equivalent`.
3. Reprise après porte humaine : `lease_expired` / `lease_conflict` sur runs multi-étapes longs.
4. Tag `v0.2.0` : **hors périmètre agent** — propriétaire uniquement.
5. Témoins T1/T2/T3 : **GREEN** (exécutés localement sur ce gel).

## 10. SHA pour propriétaire (tag `v0.2.0`)

| Réf | SHA |
| :--- | :--- |
| Base tip série | `b51e4d14b8dcfbe6be3cf4048ed243e0ecd09c9a` |
| Branche Lot F (après merge PR) | *à renseigner = merge commit sur `main`* |
| Gel CLI | `e49848f898b9702d1a1194687a4829f9009d932a4f9352aac82ecad7a7f793d3` |

Ne pas créer le tag dans ce lot.

## 11. Harness / docs ajoutés

- `scripts/m8_transfer_run.sh` — série A/B/C gelée  
- `scripts/m8_transfer_human_gate.sh` — pause → approve → resume  
- `docs/qa/m8_transfer/oracles/mission_c/` — BRIEF + oracle JS  
- `docs/qa/m8_transfer/README.md` · `logs_index/m8_lotf_live.txt`  
- Empreintes `docs/qa/m7_transfer/{IDENTITY,FINGERPRINTS}_M8_LOTF.txt`

## 12. Réqualif offline locale

| Commande | Statut |
| :--- | :---: |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** `WITNESSES_GREEN` |
| `vendor/` pins | **OK** `2c8972af` / `ea802b77` |
