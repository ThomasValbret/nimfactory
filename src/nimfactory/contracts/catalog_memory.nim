## Project catalog memory: facts, conventions, promotion decisions (0.1).
## Invalidated conventions leave the active context. Pure contracts only.

import std/[json, strutils, sequtils, tables]
import ./ids
import ./errors
import ./validate
import ./canonical

const
  CatalogMemorySchema* = "nimfactory.catalog-memory/0.1"
  ProjectFactSchema* = "nimfactory.project-fact/0.1"
  ConventionSchema* = "nimfactory.convention/0.1"
  PromotionDecisionSchema* = "nimfactory.promotion-decision/0.1"

type
  ProjectFact* = object
    schema*: string
    factId*: string
    scope*: string              ## project | recipe | case
    key*: string
    value*: string
    proof*: string              ## evidence / oracle / receipt id
    active*: bool
    createdAt*: string

  ConventionRecord* = object
    schema*: string
    conventionId*: string
    kind*: string               ## verified | failure_mode | test_command
    key*: string
    value*: string
    recipeId*: string
    recipeVersion*: int
    proof*: string
    active*: bool
    invalidatedAt*: string
    invalidationReason*: string
    createdAt*: string

  PromotionDecision* = object
    schema*: string
    decisionId*: string
    proposalId*: string
    recipeId*: string
    recipeVersion*: int
    authorization*: string
    decidedAt*: string
    fingerprint*: string

  CatalogMemory* = object
    schema*: string
    projectId*: string
    facts*: seq[ProjectFact]
    conventions*: seq[ConventionRecord]
    promotions*: seq[PromotionDecision]
    compareReceiptId*: string
    fingerprint*: string

const
  FactAllowed = [
    "schema", "fact_id", "scope", "key", "value", "proof", "active", "created_at"
  ]
  ConventionAllowed = [
    "schema", "convention_id", "kind", "key", "value", "recipe_id",
    "recipe_version", "proof", "active", "invalidated_at", "invalidation_reason",
    "created_at"
  ]
  PromotionAllowed = [
    "schema", "decision_id", "proposal_id", "recipe_id", "recipe_version",
    "authorization", "decided_at", "fingerprint"
  ]
  CatalogAllowed = [
    "schema", "project_id", "facts", "conventions", "promotions",
    "compare_receipt_id", "fingerprint"
  ]

proc projectFactToJson*(f: ProjectFact): JsonNode =
  %*{
    "schema": (if f.schema.len > 0: f.schema else: ProjectFactSchema),
    "fact_id": f.factId,
    "scope": f.scope,
    "key": f.key,
    "value": f.value,
    "proof": f.proof,
    "active": f.active,
    "created_at": f.createdAt
  }

proc projectFactFromJson*(j: JsonNode): ProjectFact =
  if j.isNil or j.kind != JObject: return
  rejectUnknownKeys(j, FactAllowed, "project_fact")
  result.schema = j{"schema"}.getStr(ProjectFactSchema)
  result.factId = j{"fact_id"}.getStr
  result.scope = j{"scope"}.getStr
  result.key = j{"key"}.getStr
  result.value = j{"value"}.getStr
  result.proof = j{"proof"}.getStr
  result.active = j{"active"}.getBool(true)
  result.createdAt = j{"created_at"}.getStr

proc conventionToJson*(c: ConventionRecord): JsonNode =
  %*{
    "schema": (if c.schema.len > 0: c.schema else: ConventionSchema),
    "convention_id": c.conventionId,
    "kind": c.kind,
    "key": c.key,
    "value": c.value,
    "recipe_id": c.recipeId,
    "recipe_version": c.recipeVersion,
    "proof": c.proof,
    "active": c.active,
    "invalidated_at": c.invalidatedAt,
    "invalidation_reason": c.invalidationReason,
    "created_at": c.createdAt
  }

proc conventionFromJson*(j: JsonNode): ConventionRecord =
  if j.isNil or j.kind != JObject: return
  rejectUnknownKeys(j, ConventionAllowed, "convention")
  result.schema = j{"schema"}.getStr(ConventionSchema)
  result.conventionId = j{"convention_id"}.getStr
  result.kind = j{"kind"}.getStr
  result.key = j{"key"}.getStr
  result.value = j{"value"}.getStr
  result.recipeId = j{"recipe_id"}.getStr
  result.recipeVersion = j{"recipe_version"}.getInt
  result.proof = j{"proof"}.getStr
  result.active = j{"active"}.getBool(true)
  result.invalidatedAt = j{"invalidated_at"}.getStr
  result.invalidationReason = j{"invalidation_reason"}.getStr
  result.createdAt = j{"created_at"}.getStr

proc promotionToJson*(p: PromotionDecision): JsonNode =
  %*{
    "schema": (if p.schema.len > 0: p.schema else: PromotionDecisionSchema),
    "decision_id": p.decisionId,
    "proposal_id": p.proposalId,
    "recipe_id": p.recipeId,
    "recipe_version": p.recipeVersion,
    "authorization": p.authorization,
    "decided_at": p.decidedAt,
    "fingerprint": p.fingerprint
  }

proc promotionFromJson*(j: JsonNode): PromotionDecision =
  if j.isNil or j.kind != JObject: return
  rejectUnknownKeys(j, PromotionAllowed, "promotion_decision")
  result.schema = j{"schema"}.getStr(PromotionDecisionSchema)
  result.decisionId = j{"decision_id"}.getStr
  result.proposalId = j{"proposal_id"}.getStr
  result.recipeId = j{"recipe_id"}.getStr
  result.recipeVersion = j{"recipe_version"}.getInt
  result.authorization = j{"authorization"}.getStr
  result.decidedAt = j{"decided_at"}.getStr
  result.fingerprint = j{"fingerprint"}.getStr

proc catalogMemoryToJson*(c: CatalogMemory): JsonNode =
  var facts = newJArray()
  for f in c.facts: facts.add(projectFactToJson(f))
  var conv = newJArray()
  for x in c.conventions: conv.add(conventionToJson(x))
  var prom = newJArray()
  for p in c.promotions: prom.add(promotionToJson(p))
  result = %*{
    "schema": (if c.schema.len > 0: c.schema else: CatalogMemorySchema),
    "project_id": c.projectId,
    "facts": facts,
    "conventions": conv,
    "promotions": prom,
    "compare_receipt_id": c.compareReceiptId,
    "fingerprint": c.fingerprint
  }

proc catalogMemoryFromJson*(j: JsonNode): CatalogMemory =
  if j.isNil or j.kind != JObject: return
  rejectUnknownKeys(j, CatalogAllowed, "catalog_memory")
  result.schema = j{"schema"}.getStr(CatalogMemorySchema)
  result.projectId = j{"project_id"}.getStr
  result.compareReceiptId = j{"compare_receipt_id"}.getStr
  result.fingerprint = j{"fingerprint"}.getStr
  result.facts = @[]
  result.conventions = @[]
  result.promotions = @[]
  let facts = j{"facts"}
  if facts != nil and facts.kind == JArray:
    for f in facts: result.facts.add(projectFactFromJson(f))
  let conv = j{"conventions"}
  if conv != nil and conv.kind == JArray:
    for c in conv: result.conventions.add(conventionFromJson(c))
  let prom = j{"promotions"}
  if prom != nil and prom.kind == JArray:
    for p in prom: result.promotions.add(promotionFromJson(p))

proc catalogMemoryFingerprint*(c: CatalogMemory): string =
  var copy = c
  copy.fingerprint = ""
  sha256Hex(canonicalJson(catalogMemoryToJson(copy)))

proc validateCatalogMemory*(c: CatalogMemory; path = "catalog_memory") =
  let j = catalogMemoryToJson(c)
  requireObject(j, path)
  rejectUnknownKeys(j, CatalogAllowed, path)
  if j{"schema"}.getStr != CatalogMemorySchema:
    raise newFactoryError(fecValidationFailed,
      path & " schema mismatch", phase = "catalog_memory")
  if c.projectId.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".project_id required", phase = "catalog_memory")
