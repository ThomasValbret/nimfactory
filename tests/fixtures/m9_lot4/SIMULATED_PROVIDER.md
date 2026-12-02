# M9 Lot 4 — simulated provider responses (offline)

Comparison scope: same objective, same model id (`sim`), same external oracles,
same empty-folder builder cwd. Tracks differ only by execution mode.

| Track | Mode | Simulated broker behaviour |
| --- | --- | --- |
| A | `json_patch` | Single ChangeSet creating `src/greeter.py` + `tests/test_greeter.py` |
| B | `tooled` | ReAct: wasted `workCommand` probes for test runner, then `workCreate`×2 |
| C | `tooled` + specialist RO | Same coder edits as B success path; specialist via `startDelegation` + DecisionContext diagnoses `test_command=python -m pytest -q` (no write) |

Accounting: scripted costs use `accounting_kind=reported` for known micro-USD;
unknown outcomes stay `unknown` (never coerced to zero).

First result is kept even when a track fails the oracle.