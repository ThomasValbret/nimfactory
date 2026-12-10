# M12-R3b — Independent brief inventory and review

Base main 350aa4fe26d3b5de5eec46c7c1f5f6af99a9ed90 (#77 merged, CI green). No paid provider calls during development.

## Host policy

Set NIMFACTORY_REQUIRE_BRIEF_COVERAGE=1 before launching CLI/Studio. For an explicit model-produced plan admitted by R3a, the engine calls a brief-only extractor and an independent reviewer through existing planned direct profiles, budget ledger and usage rollups. It refuses publication if either response fails or the mapping is incomplete. Legacy defaults and typed recipes are unchanged. Strict projects retain their inventory and require review for subsequent revisions even if the environment flag is removed; the engine strips any model-supplied host_brief_review at the plan root. A reviewed project cannot switch to an unreviewed typed recipe through ask.

## Evidence boundaries

Inventory is bound to the exact brief SHA-256; every quote is a nonempty exact substring, every requirement has a host-generated ID. Review maps all extracted requirements once to exact active R3a check tokens and R1b IDs, with a rationale and counterexample. Structural-only mapping cannot cover behavior, constraint or input_variation. Variation needs distinct runtime inputs and distinct expected observation fields for the same invocation target, or host oracle. This is a necessary heuristic, not sufficient mutation evidence. Receipt reviewed_not_proven, never substitutes for physical CheckResults. Review providers and token usage are recorded; no automatic recovery of failed review. Two extra calls on initial plan, one on revision with retained inventory.

## Tests

Existing mandatory Wave B engine suite: forged quote, matching case pair, same-output and different-target negatives; actual HTTP mock ask rejects structural mapping, accepts covered mapping, revision with environment disabled still rejects insufficient mapping and preserves v1. No test removed.

## Limits

Opt-in to avoid changing legacy call counts and unqualified live behavior; same provider/model may fill independent contexts. Not a complete semantic guarantee: extractor can miss requirements, reviewer can misjudge counterexamples, no actual mutation execution, distinct expectations can be logically compatible, recipe oracle trust is host policy. Original brief only, later refinements are not separately extracted. Review is after R3a, no auto-repair. CI required; no local compilation. Before default-on, qualify real extraction/mapping, failure recovery and refinement coverage.
