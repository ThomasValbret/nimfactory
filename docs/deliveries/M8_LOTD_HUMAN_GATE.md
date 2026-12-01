# Livraison M8 Lot D — Porte humaine Studio

Date : 2026-12-01  
Branche : `cursor/m8-lotD-human-gate`  
Base : `037d8e2` (Lot A mergé)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, vendor porcelain vide)

## Objectif

Exposer la porte humaine nimgraph (C9) à Studio et à la CLI : adaptateur
`HumanInputPort` sur le patron M7 lease/accounting ; commandes
`approve_step` / `reject_step` ; projection Studio pure (aucun verdict
navigateur) ; parité events/snapshot CLI.

## Code

| Zone | Changement |
| :--- | :--- |
| `adapters/nimgraph/human_bridge.nim` | `HumanDecisionStore` → `HumanInputPort` ; `withGraphHumanPort` ; sync post-commande |
| `adapters/nimgraph/executor_adapter.nim` | Câble `humanPort` / `humanStore` sur `RunConfig` |
| `contracts/ports.nim` | `ValidCommandKinds` + `approve_step` / `reject_step` |
| `project/types.nim` | `HumanGateRecord`, `human_gates`, `pending_human_gates` |
| `project/pipeline.nim` | Enqueue à `pause` / `pause_after_step` ; `projectApproveStep` / `projectRejectStep` |
| `application/project_command.nim` | Dispatch CommandEnvelope (sans import adaptateur — pureté P2) |
| `application/compose.nim` | Sync bridge après approve/reject |
| `application/project_view.nim` | Snapshot + capabilities + parcours |
| `cli/cli.nim` | `approve-step` / `reject-step` |
| `studio/client.nim` | Panneau porte humaine → POST `approve_step` / `reject_step` |
| `nimfactory_studio.nim` | Sync bridge sur worker / commande courte |

## Comportement

1. `pause` et `pause_after_step` déposent une entrée `pending_human_gates`
   (idempotente par `step_id`).
2. `approve_step` / `reject_step` exigent `--step-id` + porte en attente ;
   émettent `human.step_approved` / `human.step_rejected` ; rejeu
   `command_id` sans double enregistrement.
3. Studio projette `pending_human_gates` et les boutons déclarés par
   `capabilities.commands` — aucun calcul de verdict côté client.
4. L'adaptateur alimente `HumanInputPort` (poll/confirm) pour les graphes
   `ncHuman` via le store partagé process.

## Preuve avant `done`

Aucune voie rapide. Les témoins T1/T2/T3 restent bloqués. Le client Studio
ne déduit pas de succès.

## Tests / réqualif (sorties réelles)

| Commande | Statut | Sortie |
| :--- | :---: | :--- |
| `tests/adapters/test_human_bridge.nim` | **OK** | `test_human_bridge: ok` |
| `tests/f5/test_human_gate_adapter.nim` | **OK** | `test_human_gate_adapter: ok` |
| `tests/project/test_human_gate_commands.nim` | **OK** | `test_human_gate_commands: ok` |
| `tests/studio/test_human_gate.nim` | **OK** | `test_human_gate studio: ok` |
| `tests/f0/test_contracts_v02.nim` | **OK** | `test_contracts_v02: ok` |
| `tests/f0/test_contracts_purity.nim` | **OK** | `test_contracts_purity: ok` |
| `tests/service/test_command_envelope_events.nim` | **OK** | `test_command_envelope_events: ok` |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** | `WITNESSES_GREEN all T1/T2/T3 blocked` |
| `bash scripts/test_wave_a.sh` | **OK** | `WAVE_A_TESTS_OK count=17 sdk=2c8972af… pin_verified=yes` |

CLI (aide) :

```
project create|…|confirm|approve-step|reject-step|snapshot --store PATH [options]
```

Empreintes binaires (build local de réqualif) :

- `build/nimfactory_cli` : `8a6f4196816eb67b2f9eac51f5a5dc6898f14c8bfee9399405be4e5ce1639c0e`
- `build/nimfactory-studio` : `c35780e0ec5a89969b855983c549e1421e0941d02d6fd043600b5bbf736a11c6`

Vendor : `git status --porcelain` vide sous `vendor/NimAgentLibrary` et
`vendor/nimgraph` ; SHA = pins `SOURCE_REVISION`.

## Limites

- La sync `HumanInputPort` vit dans `compose` / Studio (pas dans
  `project_command`, pureté P2).
- Pas de bump de schéma CommandEnvelope : kinds ajoutés à la somme fermée
  `ValidCommandKinds` existante (`nimfactory.command-envelope/0.2`).
- E2E 100 hors ligne : non rejoué dans ce lot si CI offline le couvre ;
  Wave A + Studio + témoins exécutés localement.

## Suite

Lots B/C/E selon dépendances du mandat ; lot F en clôture.
