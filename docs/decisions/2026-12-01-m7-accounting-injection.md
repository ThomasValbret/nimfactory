# Décision — Comptabilité injectable (M7 lot 2)

Date : 2026-12-01

## Contexte

nimgraph V1 fournit une comptabilité injectable (`AccountingSink`, clause C5). nimfactory possède `BudgetLedger` (mémoire + journal fichier F14) comme autorité micro-USD des missions et de `NimagentAgentBuilder`.

## Options

| Option | Description |
| :--- | :--- |
| A | Laisser nimgraph développer un `MemoryAccountingLedger` parallèle quand un graphe s'exécute |
| B | Injecter `BudgetLedger` comme unique `AccountingSink` côté consommateur |

## Choix

**Option B.**

## Justification

Invariant AGENTS.md « autorité unique » : un seul `BudgetLedger` par exécution. Le compte injectable ne doit pas porter une seconde caisse. Le pont `budgetLedgerAsAccountingSink` adapte `reserve` / `settle` / `markUnknown` / `releaseBeforeSend` / `snapshot` vers le ledger factory sans allouer de ledger nimgraph.

## Impact mesuré

- Ajout : `adapters/nimgraph/accounting_bridge.nim` + champ `accountingLedger` / `accountingSink` sur `NimgraphExecutorAdapter`.
- Suppression évitée : aucun second grand livre créé dans `src/` (grep `newMemoryAccounting` = 0 hors vendor).
- Vecteur : `tests/adapters/test_accounting_bridge.nim` (plafond partagé, settle, release).
