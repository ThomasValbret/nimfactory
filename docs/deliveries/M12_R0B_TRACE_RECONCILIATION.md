# M12-R0b — Private campaign trace reconciliation

Base main f9084c9195033b9ded4324516d1d0dea519cf0ac (#82 merged, CI green).

## Run a fresh campaign

Use an exclusive new project/store and private 0700 directory outside candidate/worktrees:

```bash
umask 077
export NIMFACTORY_PRIVATE_TRACE_DIR="$(mktemp -d /tmp/nf-campaign-XXXXXXXX)"
# Run CLI/Studio and stop all writers before audit.
python3 scripts/audit_private_trace.py --trace-dir "$NIMFACTORY_PRIVATE_TRACE_DIR" --store /path/state.sqlite --project project-id --artifacts /path/artifacts/check_artifacts
```

Exit 0 = recorded scope reconciles; exit 2 = not qualified. The report contains only counts and issue codes, not raw prompts/responses. Keep raw directory, SQLite (including WAL if present), ledger directory, artifacts and candidate snapshots private. Do not commit raw traces.

## Correlation

Project lease activations ask/revise/step/run create private intent before effects and completion on return, with project, command ID when present, plan version at lease acquisition, step, epoch, attempt, parent run activation. Planned sends get a separate intent/completion even if preflight refuses; use the exact ledger attempt ID. Broker and agent metadata carry activation correlation. Existing SDK HTTP bodies and demFull native journal remain source of observations. Hashes of intent/exchange/journal/context/capability files, atomic metadata rename; missing completion or temporary file is not a successful receipt. Transactional state commits in trace mode produce correlated checkpoints even when prior code supplied no event kind, with exact private state snapshot, hash, version, verdict and accepted tree hash. The auditor resolves every correlated committed snapshot, verifies its bytes and checks stored observation manifests/objects and the final accepted tree content manifest. Existing SQLite and ledger remain authoritative.

Auditor cross-checks private file integrity and permissions, planned/broker joins, SDK transport and native event counts, activation and parent counts, SQLite lease boundaries and event sequence, ledger reservation and settlement identity/cost. Rejects unknown costs, missing trace, orphaned ledger attempt and unresolved outcome. Supports the normal synchronous project path; no fake capture is generated for a custom broker.

## Qualification

Existing real local HTTP plan-to-done fixture runs with a private trace root. Asserts exactly three physical exchanges, matching planned calls and a complete audit, then deletes one broker folder and requires nonzero audit and missing broker diagnostic. Existing suite unchanged except added assertions.

## Limitations

This is a reconciliation gate for fresh stopped campaigns, not an exhaustive forensic proof. SDK hook remains post-response/exception, so SIGKILL can leave only intention; absent transport ID is reported as a count. No SDK pin change, no universal pre-send capture, no fsync/power-loss guarantee, no signing, no quotas/rotation/encryption. Thread-local scope covers synchronous path; async propagation, specialist or alternate paths not matching totals must fail the audit, not be assumed covered. Trace privacy is opt-in; raw payload can contain secrets beyond active-key redaction. Auditor does not prove semantic correctness, check every unreferenced artifact or guarantee every tool's external effect was captured. Existing non-project low-level paths are outside this gate. No paid inference or local compilation. R6 must qualify native and multiple real providers and resolve audit gaps before accepting campaign results.

## Additional native witness

A real SDK native coder with the same loopback HTTP server receives a tool call, creates hello.py through workCreate, completes and seals through the independent verifier. The audit must join the agent journal with its two broker invocations and the planner invocation, then reject a deliberately truncated native journal. Ledger snapshot cost is compared with the original usage receipt fields and the durable settle event; orphan step leases include unreleased leases. These checks are mandatory in the engine suite, not a claim of successful qualification before CI.

## CI correction: actual lease identity and final observations

Run 48732052447: 10/11 test jobs passed. The direct HTTP witness reached the independent audit with three physical exchanges, three settled reservations, four state snapshots, but exposed two defects. Lease attempt IDs (att-1, etc.) are scoped to activation keys, not globally unique: include run, plan version, step, branch, attempt, epoch in both sides of the join. Delivery ledger used an artificial art-obs-* for named structural checks even when the real CheckResult existed; preserve exact matching receipts for all check kinds, without changing their observation, tree, kind, exit or outcome. Legacy aggregate projections without a matching receipt remain explicitly unqualified by the independent audit. Additional counterexample changes a step completion lease outcome and verifies rejection before restoring it. The original missing-capture and truncated-journal tests are retained.
