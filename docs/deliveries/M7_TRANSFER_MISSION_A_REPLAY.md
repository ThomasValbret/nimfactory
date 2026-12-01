# Rejoue mission A — M7 transfert (post PR #16)

Date : 2026-12-01  
Branche : `cursor/m7-files-shape-truncation-d80b`  
SHA gel : `eaa688062153f097d8802a58e3a68223df25ec6f`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…`  
Fournisseur : **Gemini** `gemini-3.8-flash` — 0 inject / 0 reprise humaine  
Journal : `/tmp/m7_transfer/logs/20261201T151417Z_mission_a_replay12/`

## Gel

| Artefact | sha256 |
| :--- | :--- |
| CLI | `a8a2661eb190c588f6a5341e82c4fe49d269b6150694f48a7d366b32438b6a81` |
| Studio | `1b7ed9f655526f19855d1ffeb04787918477a17b915249198d094d6ee2c93427` |

Précontrôle empreinte CLI == `docs/qa/m7_transfer/FINGERPRINTS.txt` (**OK**).

## Correctifs moteur inclus dans ce gel (après merge PR #16)

- Récupération troncature ChangeSet + forme `files[]` + revise tronqué  
- No-op identique accepté si postconditions déjà vraies  
- Coercion critères : `stdout_exact` depuis objectif, `file_exists:pair_diff.py`, pas de `cli_cases` nu, pas de `program_runs` prématuré  
- `file_exists` nu accepte les sources package ; cibles faibles (`tests/__init__`) ignorées pour l’entrée  
- Récupération ask tronquée ; revise après échec de recovery  
- Stub README moteur **uniquement** après exhaustion de recovery (non utiliséé sur cette rejoue : README créé par le modèle en step_5)

## Mission A — cwd vide

| Champ | Valeur |
| :--- | :--- |
| `command_id` | `m7-transfer-mission_a-20261201T151417Z-replay12` |
| Cwd | `/tmp/m7_transfer/builder/mission_a_replay12` (vide) |
| CLI exit | `3` |
| Verdict moteur | `blocked` — contrôle obligatoire historique `file_exists:pair_diff/__init__.py` non rejoué à la clôture (toutes les étapes `done`) |
| `accepted_tree_ref` | `…/trees/step_6_final_verification` |
| `accepted_tree_hash` | `c55f54f589ad58a2311ed4b8a1c2dddc5de92aa7afd966ebdea814f1419649ee` |
| Appels API | 15 (usage `_total.calls` 16) |
| Jetons `_total` | prompt `44749` · completion `7196` · reasoning `19600` · total `51945` |
| Coût | **`60553` micro-USD** (`accounting_kind=estimated`) ≈ `$0.0606` |
| Contrôles step_6 | `program_runs` + `stdout_exact:4 3 1` **passed** |
| Oracle indépendant | **`ok=true`** (entrypoint, tests, README, stdout `4 3 1`) |

### Interventions (résumé)

1. ask (+ recovery plan) → plan v1  
2. step_1 trunc → recovery_exhausted → revise v2  
3. step_1..4 presence OK (`pair_diff.py`, package, cli, tests)  
4. step_5 README : parse_error → revise v3 → README OK  
5. step_6 final : stdout exact `4 3 1` OK  

## Impact critère M7

| Mission | Oracle | Notes |
| :--- | :---: | :--- |
| A `pair_diff` | **PASS** | cette rejoue |
| B `formal_greeting` | **PASS** | série lot 4 initiale |

Critère lot 4 « deux missions réussies sans assistance (oracle indépendant, 0 inject) » : **atteint**.  
Limite connue : le moteur peut rester `ok=false` / `blocked` sur contrôles historiques non rejoués alors que l’arbre accepté et l’oracle sont verts (même famille que B `apply_failed` avec oracle PASS).

## Reproduction oracle

```bash
python3 /tmp/m7_transfer/eval/mission_a/oracle_assert.py \
  /tmp/m7_transfer/art/mission_a_20261201T151417Z/trees/step_6_final_verification
# → ok=true
```
