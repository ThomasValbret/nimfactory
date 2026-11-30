# Livraison DEM-9 — parcours Studio (proposition → diff → revue → résultat → reprise)

Date : 2026-11-30  
Branche : `cursor/studio-parcours-dem9-61e3`  
Source lecture seule : `nimagent_origine` `master@1140710be042e09827f711d7b977a1fa6a7273d9`

## Décision

| Élément origine | Décision | Motif |
| --- | --- | --- |
| `web/{index.html,style.css,app.js}` | **exclu** (remplacé) | Studio SPA Nim/JS déjà présent ; ne pas doubler le cockpit Happyx |
| Rendus `cockpit_*` / `mission_*_render` / `trace_matrix_*` / `patch_*` / `promotion_*` | **adapter** (projection) | Concepts repris dans `application/parcours.nim` sur événements moteur existants |
| `assistant_http_server` / `daemon` / `session_manager` / `cli` / `tui` | **exclu** | Parcours extrait ; surfaces HTTP/daemon assistant non portées |
| Goal / journal SDK / candidature / publication | **conservés SDK** | Hors lot ; pin NimAgentLibrary mis à jour |
| Journal d’exécution Studio (`nf_events`) | **conservé / enrichi** | Pas le journal SDK ; projection cliquable du RunStore |

## Contenu livré

- `src/nimfactory/application/parcours.nim` — classification pure des `kind` moteur → 5 étapes ; focus déclaré (vue/onglet/étape)
- `src/nimfactory/application/project_view.nim` — alias `readable_diff` ↔ `diff` ; champ `parcours` sur le snapshot
- `src/nimfactory/studio/client.nim` — bandeau parcours + journal cliquable ; un clic = état correspondant
- `src/nimfactory/studio/studio.css` — styles parcours
- `tests/studio/test_parcours.nim` — classification, focus, snapshot, contrôles front statiques (style `test_front_*`)
- Pin SDK : `bf22665` → `3e39e820807b18629ff36c2eb1bc2360ce46fc7a` (`SOURCE_REVISION`, `fetch_sdk.sh`, `test_wave_a.sh`, `nimfactory.nimble`)

## Mapping événements → étapes

| Étape | Kinds moteur (extrait) |
| --- | --- |
| proposition | `project.ask`, `project.created`, `project.mandate`, `project.step_running` |
| diff | `project.step` avec verdict accepté + diff d’étape |
| revue | `project.revise`, `confirm.responded`, `step.reassigned`, sticky `revise_plan_pending` |
| résultat | `project.step` en échec, `project.step_refused`, `project.verify_failed`, … |
| reprise | `project.resume`, `project.resumed`, `project.paused`, `project.aborted` |

## Témoins

```bash
export PATH="/home/ubuntu/nim-2.4.0/bin:$PATH"
cd <worktree>
bash scripts/fetch_sdk.sh
nim c -r --path:src --path:vendor/NimAgentLibrary/src -o:build/tests/test_parcours tests/studio/test_parcours.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src -o:build/tests/test_project_view tests/studio/test_project_view.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src -o:build/test_project_command tests/studio/test_project_command.nim
nim e scripts/build_studio.nims --js-only
nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_contracts_v02.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_contracts_purity.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_a1_r5.nim
```

Observé : suites parcours 5/5 OK ; project_view OK ; project_command OK ; client.js SuccessX ; F0 subset OK ; vendor SHA = pin.

## Écarts pin SDK

| Réf | SHA |
| --- | --- |
| Pin nimfactory avant | `bf22665…` |
| Ancre relevé DEM-2 | `5ac86c1…` |
| Pin après DEM-9 | `3e39e82…` (= `origin/main` post #58/#59/#60) |
| PR #61 outils optionnels | non fusionnée au moment du pin — hors besoin Studio |

Goal / mémoire / jobs / traces offline restent dans le SDK ; Studio ne les re-implémente pas.

## Limites

- Pas de port de `assistant_http_server` ni des panels web origine.
- Trace matrix / promotion finalize HTTP non portés (remplacés par résumé patch + cockpit mince sur snapshot).
- `nimble testf0` résout encore `nimagent` via index public (échec attendu hors chemin vendor) ; utiliser les commandes `nim c --path:vendor/...` ou `scripts/test_wave_a.sh`.
- Campagne E2E navigateur non rejouée dans ce lot (témoin unitaire + front statique).
