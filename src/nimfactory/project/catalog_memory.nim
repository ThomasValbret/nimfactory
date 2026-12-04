## D2 — catalog memory: facts, conventions, promotion, active-context filter.
## Domain-pure. Builds on race_receipt / recipe_improvement without auto-promote.

import std/[json, strutils, sequtils, times, tables]
import ../contracts/[catalog_memory, recipe_improvement, race_receipt, errors,
  canonical, ids]
import ./types
import ./race_receipt as rr

export catalog_memory

proc utcStamp(): string =
  now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc emptyCatalog*(projectId: string): CatalogMemory =
  CatalogMemory(
    schema: CatalogMemorySchema,
    projectId: projectId,
    facts: @[],
    conventions: @[],
    promotions: @[],
    compareReceiptId: "",
    fingerprint: ""
  )

proc loadCatalogFromDoc*(doc: ProjectDoc): CatalogMemory =
  if doc.catalogMemory.isNil or doc.catalogMemory.kind != JObject:
    return emptyCatalog(doc.projectId)
  result = catalogMemoryFromJson(doc.catalogMemory)
  if result.projectId.len == 0:
    result.projectId = doc.projectId

proc storeCatalog*(doc: var ProjectDoc; cat: CatalogMemory) =
  var c = cat
  if c.schema.len == 0: c.schema = CatalogMemorySchema
  if c.projectId.len == 0: c.projectId = doc.projectId
  c.fingerprint = catalogMemoryFingerprint(c)
  validateCatalogMemory(c)
  doc.catalogMemory = catalogMemoryToJson(c)

proc recordFact*(
    cat: var CatalogMemory;
    scope, key, value, proof: string
): ProjectFact =
  if scope.strip().len == 0 or key.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "fact requires scope and key", phase = "catalog_memory")
  if proof.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "fact requires proof", phase = "catalog_memory")
  result = ProjectFact(
    schema: ProjectFactSchema,
    factId: "fact-" & key & "-" & $cat.facts.len,
    scope: scope.strip(),
    key: key.strip(),
    value: value,
    proof: proof.strip(),
    active: true,
    createdAt: utcStamp()
  )
  cat.facts.add(result)
  cat.fingerprint = catalogMemoryFingerprint(cat)

proc recordConvention*(
    cat: var CatalogMemory;
    kind, key, value, recipeId: string;
    recipeVersion: int;
    proof: string
): ConventionRecord =
  ## Verified convention / failure mode / test_command declaration.
  if kind.strip().len == 0 or key.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "convention requires kind and key", phase = "catalog_memory")
  if proof.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "convention requires proof", phase = "catalog_memory")
  result = ConventionRecord(
    schema: ConventionSchema,
    conventionId: "conv-" & key & "-v" & $recipeVersion & "-" & $cat.conventions.len,
    kind: kind.strip(),
    key: key.strip(),
    value: value,
    recipeId: recipeId,
    recipeVersion: recipeVersion,
    proof: proof.strip(),
    active: true,
    createdAt: utcStamp()
  )
  cat.conventions.add(result)
  cat.fingerprint = catalogMemoryFingerprint(cat)

proc invalidateConvention*(
    cat: var CatalogMemory;
    conventionId, reason: string
): ConventionRecord =
  if conventionId.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "convention_id required", phase = "catalog_memory")
  var found = false
  for i in 0 ..< cat.conventions.len:
    if cat.conventions[i].conventionId == conventionId:
      cat.conventions[i].active = false
      cat.conventions[i].invalidatedAt = utcStamp()
      cat.conventions[i].invalidationReason =
        if reason.len > 0: reason else: "explicit_invalidation"
      result = cat.conventions[i]
      found = true
      break
  if not found:
    raise newFactoryError(fecValidationFailed,
      "convention not found: " & conventionId, phase = "catalog_memory")
  cat.fingerprint = catalogMemoryFingerprint(cat)

proc activeConventions*(cat: CatalogMemory): seq[ConventionRecord] =
  ## Only active, proved conventions are transmitted into coder/prep context.
  ## Invalidated or proof-less records stay in catalog for audit only.
  for c in cat.conventions:
    if c.active and c.proof.strip().len > 0:
      result.add(c)

proc freshActiveConventions*(
    cat: CatalogMemory;
    recipeId = "";
    recipeVersion = -1;
    baseTreeHash = ""
): seq[ConventionRecord] =
  ## Active + proved + optional scope freshness (recipe / base tree).
  for c in activeConventions(cat):
    if recipeId.len > 0 and c.recipeId.len > 0 and c.recipeId != recipeId:
      continue
    if recipeVersion >= 0 and c.recipeVersion > 0 and c.recipeVersion != recipeVersion:
      continue
    ## baseTreeHash divergence: convention proof may encode tree; if provided
    ## as "tree:<hash>" require match; otherwise keep when proof present.
    if baseTreeHash.len > 0 and c.proof.startsWith("tree:"):
      if c.proof != "tree:" & baseTreeHash:
        continue
    result.add(c)

proc renderCatalogBriefing*(
    cat: CatalogMemory;
    recipeId = "";
    recipeVersion = -1;
    baseTreeHash = ""
): string =
  ## Text injected into implementer / prep prompts — active fresh only.
  let convs = freshActiveConventions(cat, recipeId, recipeVersion, baseTreeHash)
  if convs.len == 0:
    return ""
  result = "Conventions catalogue (approuvées, prouvées, actives):\n"
  for c in convs:
    result.add("- [" & c.kind & "] " & c.key & " = " & c.value &
      " (proof=" & c.proof & ")\n")

proc activeFacts*(cat: CatalogMemory; scope = ""): seq[ProjectFact] =
  for f in cat.facts:
    if f.active and (scope.len == 0 or f.scope == scope):
      result.add(f)

proc activeContextPayload*(cat: CatalogMemory): JsonNode =
  ## What the engine may transmit: active facts + conventions only.
  var facts = newJArray()
  for f in activeFacts(cat): facts.add(projectFactToJson(f))
  var conv = newJArray()
  for c in activeConventions(cat): conv.add(conventionToJson(c))
  result = %*{
    "schema": "nimfactory.active-catalog-context/0.1",
    "project_id": cat.projectId,
    "facts": facts,
    "conventions": conv,
    "promotion_count": cat.promotions.len
  }

proc refusePromotionWhenTampered*(
    proposal: RecipeImprovement;
    expectedFingerprint: string
): bool =
  ## Modifying recipe/proof after evaluation invalidates promotion eligibility.
  let live = recipeImprovementFingerprint(proposal)
  live != expectedFingerprint or proposal.status != isEvaluated

proc persistPromotionDecision*(
    cat: var CatalogMemory;
    proposal: RecipeImprovement;
    authorization: string
): PromotionDecision =
  if authorization.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "explicit authorization required", phase = "catalog_memory")
  if proposal.status != isPromoted and proposal.status != isEvaluated:
    raise newFactoryError(fecValidationFailed,
      "promotion decision requires evaluated/promoted proposal",
      phase = "catalog_memory")
  var dec = PromotionDecision(
    schema: PromotionDecisionSchema,
    decisionId: "promo-" & proposal.proposalId,
    proposalId: proposal.proposalId,
    recipeId: proposal.candidateRecipe.recipeId,
    recipeVersion: proposal.candidateVersion,
    authorization: authorization.strip(),
    decidedAt: utcStamp(),
    fingerprint: ""
  )
  dec.fingerprint = sha256Hex(canonicalJson(promotionToJson(dec)))
  ## Recompute with empty fingerprint field semantics:
  var tmp = dec
  tmp.fingerprint = ""
  dec.fingerprint = sha256Hex(canonicalJson(promotionToJson(tmp)))
  cat.promotions.add(dec)
  discard recordFact(cat, "recipe", "promoted_recipe",
    proposal.candidateRecipe.recipeId & "@v" & $proposal.candidateVersion,
    dec.decisionId)
  discard recordConvention(cat, "verified", "promoted_recipe_version",
    $proposal.candidateVersion, proposal.candidateRecipe.recipeId,
    proposal.candidateVersion, dec.decisionId)
  cat.fingerprint = catalogMemoryFingerprint(cat)
  result = dec

proc verifySameCeiling*(tracks: openArray[TrackObservationInput]): bool =
  ## True when every declared ceiling matches. Undeclared ceilings are
  ## treated as comparable only when *all* tracks omit the field (legacy).
  var declared: seq[string] = @[]
  for t in tracks:
    let c = t.budgetCeilingMicroUsd.strip()
    if c.len > 0: declared.add(c)
  if declared.len == 0:
    return true
  if declared.len != tracks.len:
    return false
  let first = declared[0]
  for c in declared:
    if c != first: return false
  true

proc annotateTrackStatuses*(tracks: var seq[TrackObservationInput]) =
  ## Fill comparisonStatus from ID / proof / ceiling fields.
  let ceilingOk = verifySameCeiling(tracks)
  for i in 0 ..< tracks.len:
    var st = tracks[i].comparisonStatus
    if st.len == 0:
      if tracks[i].runId.strip().len == 0 and
         tracks[i].commandId.strip().len == 0 and
         tracks[i].observationSource != "client":
        st = "missing_id"
      elif not tracks[i].finalProofPresent and
           tracks[i].observationSource in ["store", "mixed"]:
        st = "no_final_proof"
      elif not ceilingOk and tracks[i].budgetCeilingMicroUsd.strip().len > 0:
        st = "non_comparable_budget"
      else:
        st = "ok"
    tracks[i].comparisonStatus = st
    if tracks[i].observationSource.len == 0:
      tracks[i].observationSource = "client"

proc compareTracksHonest*(
    projectId, briefId, oracleId: string;
    tracks: seq[TrackObservationInput];
    sameCeiling = true;
    simulatedProvider = true
): RaceReceipt =
  ## Honest A/B/C comparison — keep first results including failures.
  ## sameCeiling must be verified by caller (verifySameCeiling); never assume.
  if tracks.len == 0:
    raise newFactoryError(fecValidationFailed,
      "compare requires at least one track", phase = "catalog_memory")
  var live = tracks
  annotateTrackStatuses(live)
  var provenance = "M11 E7 honest compare; unfavorable/neutral results kept"
  if oracleId.len > 0:
    provenance.add("; oracle=" & oracleId)
  if not sameCeiling:
    provenance.add("; ceilings_diverged")
  let scope =
    if sameCeiling: "same_brief_oracles_ceilings"
    else: "ceilings_non_comparable"
  result = rr.buildRaceReceipt(RaceBuildInput(
    receiptId: "compare-" & briefId,
    recipeId: briefId,
    recipeVersion: 1,
    projectId: projectId,
    runId: "compare-" & projectId,
    comparisonScope: scope,
    simulatedProvider: simulatedProvider,
    provenance: provenance,
    events: @[],
    tracks: live
  ))
