# Livraison M7 Lot 2 — Décisions de déduplication

Date : 2026-12-01  
Branche : `cursor/m7-lot2-dedup-87a0`  
Base : `da9d011` (lot 1 mergé)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, vendor porcelain vide)

## Décisions publiées

| Décision | Choix | Fichier |
| :--- | :--- | :--- |
| Baux / époques | Conserver `nf_leases` pour étapes projet ; consommer `LeaseStore` nimgraph pour activations DAG | `docs/decisions/2026-12-01-m7-leases-ownership.md` |
| Comptabilité | `BudgetLedger` injecté comme unique `AccountingSink` | `docs/decisions/2026-12-01-m7-accounting-injection.md` |
| Reprise | Frontières NimAgent / nimgraph / nimfactory confirmées | `docs/decisions/2026-12-01-m7-resume-boundaries.md` |

## Code

- `src/nimfactory/adapters/nimgraph/lease_bridge.nim` — installation explicite du `LeaseStore` C2
- `src/nimfactory/adapters/nimgraph/accounting_bridge.nim` — pont `BudgetLedger` → `AccountingSink`
- `src/nimfactory/adapters/nimgraph/executor_adapter.nim` — câble lease + ledger/sink sur `RunConfig`
- Barrel `src/nimfactory/adapters/nimgraph.nim`

## Nettoyage / non-recopie

- Aucun `newMemoryAccounting*` hors vendor dans `src/`
- Pas de second journal de reprise ; pas de réécriture de `LeaseStore` pour les étapes projet
- Justification de conservation `nf_leases` : heartbeat, txn unique avec `commitProjectState`, champs owner/outcome (voir décision baux)

## Tests

| Commande | Statut |
| :--- | :---: |
| `tests/adapters/test_accounting_bridge.nim` | **OK** |
| `tests/adapters/test_lease_bridge.nim` | **OK** |
| `tests/f5/test_nimgraph_executor_adapter.nim` | **OK** |
| `tests/project/test_atomic_step_attribution.nim` | **OK** (4/4, PR #5 regress) |

## Limites

- Suppression totale de `nf_leases` non retenue (heartbeat / txn) — documentée, pas un contournement silencieux.
- Le pont comptable suit les montants via compteurs locaux du sink ; l'autorité reste le `BudgetLedger`.
