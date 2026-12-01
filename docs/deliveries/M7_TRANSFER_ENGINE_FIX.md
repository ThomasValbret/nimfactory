# Livraison — correctifs moteur M7 transfert (troncature + noop identical)

Date : 2026-12-01  
Branche : `cursor/m7-transfer-truncation-noop-d80b`  
Base : `87aef0c` (main post lot 4)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81`  
Réf. diagnostic : analyse A=`output_truncated` / B=`identical` après sur-livraison

## Objectif

Fermer structurellement les deux défauts du lot 4 sans ↑ `max_tokens` aveugle :

1. **A** — ChangeSets plus petits + reprise lean après `output_truncated` (sans re-envoyer le seed implémenteur complet).
2. **B** — apply `identical` / no-op et postconditions déjà vraies → re-verify only / skip step (`noop_accepted`), pas `apply_failed`.

## Code

| Zone | Changement |
| :--- | :--- |
| `project/plan_context.nim` | Prompt implémenteur : ChangeSet petit (idéalement 1 fichier) ; `TruncationRecoverySystemPrompt` + `buildTruncationRecoveryContext` (échantillon borné, pas de re-raisonnement complet) |
| `project/pipeline.nim` | `isProviderOutputTruncated` ; `runTruncationRecoveryTurn` avant `model_failed` ; acceptation `noopAccepted` si identical + verify OK sur l’arbre source (sans `enforceNonCommentDiff`) |
| `tests/helpers/mock_openai_server.nim` | `finish_reason` configurable (`length` → motif SDK `output_truncated`) |
| `tests/project/test_truncation_noop_recovery.nim` | Vecteurs A/B offline |
| `fixtures/demo_tasks_cli/inject/step_*` | Partiel tronqué, sur-livraison multi-fichiers, replace identical |
| `scripts/test_wave_b_m1.sh` + CI | Inclut le nouveau vecteur |

## Preuve avant verdict

- Noop accepté **uniquement** si `verifyStepCriteria` réussit sur l’arbre source (contrôles exécutés).
- Identical sans postconditions vraies → `apply_failed` inchangé (vecteur négatif).
- Témoins T1/T2/T3 : **GREEN** (bloqués).
- Aucune hausse de `max_tokens` / budget de sortie fournisseur.

## Tests hors ligne

| Commande | Statut |
| :--- | :---: |
| `tests/project/test_truncation_noop_recovery.nim` | **OK** (motif, lean recovery, small prompt, trunc→pass, noop accept, noop refuse) |
| `tests/project/test_project_run_regressions.nim` | **OK** |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |
| `tests/context/test_planner_v2.nim` | **OK** |

## Limites / suite

- Rejoue mission A (Gemini, gel neuf, 0 inject) après merge CI — reçue complémentaire / mise à jour `M7_TRANSFER.md`.
- Bascule OpenAI seulement si quota/clé Gemini.
- La recovery truncation reste **un** tour ; un second `output_truncated` laisse `model_failed`.

## Reproduction

```bash
source scripts/env_toolchains.sh
export NIMFACTORY_DISABLE_KEYS_FILE=1
nim c -r --hints:off --warnings:off --path:src \
  --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  -o:build/test_truncation_noop_recovery \
  tests/project/test_truncation_noop_recovery.nim
```
