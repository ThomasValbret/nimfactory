## Frugal SeedAssembler (v0.2): deterministic token-budgeted Seed construction.
## Pure context module: imports only std/* and nimfactory/contracts/*.

import std/[json, strutils]
import ../contracts/[ids, errors, context, canonical]

proc estimateTokens*(text: string): int =
  ## Conservative ~4 chars/token heuristic for deterministic offline budgeting.
  if text.len == 0:
    return 0
  max(1, (text.len + 3) div 4)

proc effectiveTokens(f: Fragment): int =
  if f.estTokens > 0:
    return f.estTokens
  if f.content.len > 0:
    return estimateTokens(f.content)
  0

proc computeSeedId(order: PrepOrder; binding: ModelBinding;
                   included: seq[Fragment]; budgetScope: string): SeedId =
  var fragArr = newJArray()
  for f in included:
    fragArr.add(fragmentToJson(f))
  let payload = %*{
    "schema": SeedSchema,
    "order": prepOrderToJson(order),
    "binding": modelBindingToJson(binding),
    "fragments": fragArr,
    "budget_scope": budgetScope
  }
  seedId("seed-" & sha256Hex(canonicalJson(payload))[0 ..< 16])

proc assembleSeed*(order: PrepOrder; binding: ModelBinding;
                   candidates: seq[Fragment];
                   budgetScope: string = "default"): Seed =
  ## Assemble a validated Seed within (order.maxInputTokens - order.outputReserveTokens).
  ## Raises FactoryError(fecBudgetExhausted) if required fragments exceed available budget;
  ## never silently truncates required fragments.
  validatePrepOrder(order, "prep_order")
  let effScope = if budgetScope.strip().len > 0: budgetScope.strip() else: "default"
  let available = order.maxInputTokens - order.outputReserveTokens
  if available <= 0:
    raise newFactoryError(fecBudgetExhausted,
      "prep_order available input budget <= 0 after reserve (" &
        $order.maxInputTokens & " - " & $order.outputReserveTokens & ")",
      phase = "context", refs = @[order.stage, order.purpose])

  var normalized = newSeq[Fragment](candidates.len)
  var reqTokens = 0
  var reqIds: seq[string] = @[]
  for i, rawFrag in candidates:
    var f = rawFrag
    if ($f.fragmentId).strip().len == 0:
      f.fragmentId = fragmentId("frag-" & $i)
    if f.derivation.strip().len == 0:
      f.derivation = "exact"
    f.estTokens = effectiveTokens(f)
    validateFragment(f, "candidates[" & $i & "]")
    normalized[i] = f
    if f.required:
      reqTokens += f.estTokens
      reqIds.add($f.fragmentId)

  if reqTokens > available:
    raise newFactoryError(fecBudgetExhausted,
      "required context fragments exceed input budget (" &
        $reqTokens & " > " & $available & ")",
      phase = "context", refs = reqIds)

  var keep = newSeq[bool](normalized.len)
  var usedTokens = reqTokens
  var omitted: seq[PreparationOmission] = @[]
  for i, f in normalized:
    if f.required:
      keep[i] = true
    elif usedTokens + f.estTokens <= available:
      keep[i] = true
      usedTokens += f.estTokens
    else:
      keep[i] = false
      omitted.add(PreparationOmission(
        fragmentId: f.fragmentId,
        reason: "budget_exceeded"
      ))

  var included: seq[Fragment] = @[]
  var includedIds: seq[FragmentId] = @[]
  for i, f in normalized:
    if keep[i]:
      included.add(f)
      includedIds.add(f.fragmentId)

  result = Seed(
    schema: SeedSchema,
    seedId: computeSeedId(order, binding, included, effScope),
    fragments: included,
    binding: binding,
    receipt: PreparationReceipt(
      included: includedIds,
      omitted: omitted,
      tokenAccounting: TokenAccounting(
        mode: tamEstimated,
        inputTokens: usedTokens,
        margin: available - usedTokens
      ),
      budgetScope: effScope
    )
  )
  validateSeed(result, "assembled_seed")
