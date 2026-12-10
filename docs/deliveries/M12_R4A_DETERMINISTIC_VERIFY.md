# M12-R4a — Deterministic verification steps in ordinary plans

Base main 5a849083b8f3809afa2177845b865f4c23e4a527 (#78 merged). No paid provider calls during development.

Ordinary plans and revisions can declare a pure verification step with assigned_role=verifier and execution_mode=deterministic_verify, explicit nonempty checks, no agent profile, assigned agent or write scope. The planner/reviser prompts distinguish code production from checks. The host admits named file_exists, command_case and known recipe checks (including recipe build/compile). Controls are preserved without legacy coercion. No coder override, output-budget splitting or native agent construction on this route. Existing typed recipe route remains unchanged.

Execution uses the existing verifier and check runner on a temporary external copy, checks the initial/final tree fingerprints, source freshness and receipt identity/coverage before snapshot acceptance. Failure is durable and blocks the step without sending an LLM request; the earlier accepted tree is retained. The supervisor must not auto-seal a pending explicit verification node. No new proof authority. Final mission gates remain in force.

Counterexamples in mandatory Wave B engine suite: invalid write scope, empty/ambiguous/unknown controls, real Python case on pre-existing source with global tooled mode, zero POST for step/closure, wrong output fails, mutation of copy rejected without changing source. CI required; no local compilation.

Limits: external copy is NOT an OS sandbox, check code may still have effects outside it; only tracked tree contents are compared, links refused, compiler outputs that alter tracked content are refused. Existing final recheck is unchanged. No general natural-language intent classifier; explicit planner routing, not all kinds of deterministic operations. R4b: host-controlled iteration ceilings and agent composition; R5: repair strategies and configuration recovery.
