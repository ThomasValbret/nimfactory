# M12-R4b — Host-controlled composition

Base main 178501e1827bd4f2155255d799235f34adb29b7c (#79 merged). No paid provider calls during development.

## Agent composition

One native routing rule for sizing, recovery and dispatch: deterministic verification first, explicit operator override, node-local mode, mandate default, role. Prevents native multi-file nodes from being split as JSON output patches. Host observes scope and missing files on candidate; reuses catalogue coder.create/edit/verify v1.1.0 and tool/skill capability admission. Explicit single-file fresh tasks with no local iteration declaration or command default to 8 instead of 12 inferences. Operator ceiling, recovery and uncertain scope retain established policy, always capped by catalogue and local restrictions. Tool ceiling min(catalogue, max(16, 8 * iterations)); input, output and timeout bounded by selected profile. Optional agent_profile max_tool_calls (1..128) and max_output_tokens (256..32768) can only lower the effective ceilings. Required skill wins over duplicate optional request. Actual requested limits persisted before the first send in agent_profile_resolved.host_composition; the existing SDK adapter enforces physical counters. No added model call or alternate agent builder.

## NimGraph

Upstream inspected at ThomasValbret/nimgraph ea802b771f04369fd9227ddc15984e25f15f5a81 (src/core/graph.nim, src/core/runtime_types.nim). Factory already has an adapter to the pinned GraphDef validator and runtime in adapters/nimgraph/executor_adapter.nim and typed_recipe_graph.nim. Operator clarified it is an available option, not a requirement. Leave existing integration unchanged: no second scheduler, new dependency or pin update. Consider reusing GraphDef and its runtime for future execution nodes when useful, preserving Factory leases, journal and proof authority.

## Qualification

Existing native durability test asserts persisted limits and observed scope before first broker send. Additional test exercises policy boundaries, single-file reduction, operator/recovery/local ceilings, create vs verify vs edit, unsupported optional shell, local tool/output caps, dedup required skill, native multi-file vs forced patch. No tests removed. No local Nim compiler; CI required.

Limits: scope-count heuristic not a semantic complexity estimate or a cost guarantee; no dynamic rebudgeting mid-agent or general graph scheduler migration; profile-lock exact witness qualification not expanded here; no SDK or NimGraph pin change. R5 should use diagnostics and measured receipts for revision/recovery.
