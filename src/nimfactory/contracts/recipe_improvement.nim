## Normative recipe improvement proposal (nimfactory.recipe-improvement/0.1).
## A race/trace alone grants neither permission nor proof value.
## Candidates are evaluated on a distinct case before any explicit promotion.
## Pure std/* + contracts helpers only.

import std/[json, strutils, tables]
import ./ids
import ./errors
import ./validate
import ./canonical
import ./typed_recipe

const
  RecipeImprovementSchema* = "nimfactory.recipe-improvement/0.1"

type
  ImprovementStatus* = enum
    isProposed = "proposed"
    isEvaluated = "evaluated"
    isPromoted = "promoted"
    isRejected = "rejected"
    isBlocked = "blocked"

  RecipeDiffOp* = object
    path*: string
    op*: string   ## add | remove | replace
    before*: string
    after*: string

  EvaluationRecord* = object
    caseId*: string
    distinctFromPilot*: bool
    oraclePass*: bool
    independentlyVerified*: bool
    notes*: string
    measuredAt*: string

  RecipeImprovement* = object
    schema*: string
    proposalId*: string
    status*: ImprovementStatus
    baseRecipeId*: string
    baseVersion*: int
    candidateVersion*: int
    pilotCaseId*: string
    sourceRaceReceiptId*: string
    sourceRaceFingerprint*: string
    provenance*: string          ## human-readable pilot observation
    rationale*: string
    recipeDiff*: seq[RecipeDiffOp]
    candidateRecipe*: TypedRecipe
    evaluation*: EvaluationRecord
    autoPromoteForbidden*: bool  ## always true from a trace
    promotedAt*: string
    fingerprint*: string

const
  RecipeDiffAllowed = ["path", "op", "before", "after"]
  EvaluationAllowed = [
    "case_id", "distinct_from_pilot", "oracle_pass",
    "independently_verified", "notes", "measured_at"
  ]
  ImprovementRequired = [
    "schema", "proposal_id", "status", "base_recipe_id",
    "base_version", "candidate_version", "provenance"
  ]
  ImprovementAllowed = [
    "schema", "proposal_id", "status", "base_recipe_id", "base_version",
    "candidate_version", "pilot_case_id", "source_race_receipt_id",
    "source_race_fingerprint", "provenance", "rationale", "recipe_diff",
    "candidate_recipe", "evaluation", "auto_promote_forbidden",
    "promoted_at", "fingerprint"
  ]

proc parseImprovementStatus*(s: string): ImprovementStatus =
  case s.strip().toLowerAscii
  of "proposed": isProposed
  of "evaluated": isEvaluated
  of "promoted": isPromoted
  of "rejected": isRejected
  of "blocked": isBlocked
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown improvement status: " & s, phase = "recipe_improvement")

proc `$`*(s: ImprovementStatus): string =
  case s
  of isProposed: "proposed"
  of isEvaluated: "evaluated"
  of isPromoted: "promoted"
  of isRejected: "rejected"
  of isBlocked: "blocked"

proc recipeDiffToJson*(d: RecipeDiffOp): JsonNode =
  %*{
    "path": d.path,
    "op": d.op,
    "before": d.before,
    "after": d.after
  }

proc recipeDiffFromJson*(node: JsonNode; path = "diff"): RecipeDiffOp =
  requireObject(node, path)
  rejectUnknownKeys(node, RecipeDiffAllowed, path)
  result.path = node{"path"}.getStr("")
  result.op = node{"op"}.getStr("")
  result.before = node{"before"}.getStr("")
  result.after = node{"after"}.getStr("")

proc evaluationToJson*(e: EvaluationRecord): JsonNode =
  %*{
    "case_id": e.caseId,
    "distinct_from_pilot": e.distinctFromPilot,
    "oracle_pass": e.oraclePass,
    "independently_verified": e.independentlyVerified,
    "notes": e.notes,
    "measured_at": e.measuredAt
  }

proc evaluationFromJson*(node: JsonNode; path = "evaluation"): EvaluationRecord =
  if node.isNil or node.kind != JObject:
    return EvaluationRecord()
  rejectUnknownKeys(node, EvaluationAllowed, path)
  result.caseId = node{"case_id"}.getStr("")
  result.distinctFromPilot = node{"distinct_from_pilot"}.getBool(false)
  result.oraclePass = node{"oracle_pass"}.getBool(false)
  result.independentlyVerified = node{"independently_verified"}.getBool(false)
  result.notes = node{"notes"}.getStr("")
  result.measuredAt = node{"measured_at"}.getStr("")

proc recipeImprovementToJson*(p: RecipeImprovement): JsonNode =
  var diffs = newJArray()
  for d in p.recipeDiff: diffs.add(recipeDiffToJson(d))
  result = %*{
    "schema": (if p.schema.len > 0: p.schema else: RecipeImprovementSchema),
    "proposal_id": p.proposalId,
    "status": $p.status,
    "base_recipe_id": p.baseRecipeId,
    "base_version": p.baseVersion,
    "candidate_version": p.candidateVersion,
    "pilot_case_id": p.pilotCaseId,
    "source_race_receipt_id": p.sourceRaceReceiptId,
    "source_race_fingerprint": p.sourceRaceFingerprint,
    "provenance": p.provenance,
    "rationale": p.rationale,
    "recipe_diff": diffs,
    "auto_promote_forbidden": p.autoPromoteForbidden,
    "promoted_at": p.promotedAt,
    "fingerprint": p.fingerprint
  }
  if p.candidateRecipe.recipeId.len > 0:
    result["candidate_recipe"] = typedRecipeToJson(p.candidateRecipe)
  if p.evaluation.caseId.len > 0 or p.evaluation.measuredAt.len > 0:
    result["evaluation"] = evaluationToJson(p.evaluation)

proc recipeImprovementFromJson*(node: JsonNode; path = "recipe_improvement"): RecipeImprovement =
  requireObject(node, path)
  rejectUnknownKeys(node, ImprovementAllowed, path)
  for req in ImprovementRequired:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "recipe_improvement")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, RecipeImprovementSchema)
  result.proposalId = requireTrimmedId(node, "proposal_id", path)
  result.status = parseImprovementStatus(requireNonEmptyString(node, "status", path))
  result.baseRecipeId = requireTrimmedId(node, "base_recipe_id", path)
  result.baseVersion = int(requireIntField(node, "base_version", path, minVal = 1))
  result.candidateVersion = int(requireIntField(node, "candidate_version", path, minVal = 1))
  result.pilotCaseId = node{"pilot_case_id"}.getStr("")
  result.sourceRaceReceiptId = node{"source_race_receipt_id"}.getStr("")
  result.sourceRaceFingerprint = node{"source_race_fingerprint"}.getStr("")
  result.provenance = requireNonEmptyString(node, "provenance", path)
  result.rationale = node{"rationale"}.getStr("")
  if node{"recipe_diff"}.kind == JArray:
    for idx, d in node["recipe_diff"].getElems:
      result.recipeDiff.add(recipeDiffFromJson(d, path & ".recipe_diff[" & $idx & "]"))
  if node.hasKey("candidate_recipe") and node["candidate_recipe"].kind == JObject:
    result.candidateRecipe = typedRecipeFromJson(node["candidate_recipe"])
  if node.hasKey("evaluation"):
    result.evaluation = evaluationFromJson(node["evaluation"], path & ".evaluation")
  result.autoPromoteForbidden = node{"auto_promote_forbidden"}.getBool(true)
  result.promotedAt = node{"promoted_at"}.getStr("")
  result.fingerprint = node{"fingerprint"}.getStr("")

proc recipeImprovementFingerprint*(p: RecipeImprovement): string =
  var copy = p
  copy.fingerprint = ""
  sha256Hex(canonicalJson(recipeImprovementToJson(copy)))

proc validateRecipeImprovement*(p: RecipeImprovement; path = "recipe_improvement") =
  acceptSchema(p.schema, RecipeImprovementSchema)
  if p.proposalId.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".proposal_id required", phase = "recipe_improvement")
  if p.provenance.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".provenance required", phase = "recipe_improvement")
  if not p.autoPromoteForbidden:
    raise newFactoryError(fecValidationFailed,
      path & ".auto_promote_forbidden must be true (trace alone is not permission)",
      phase = "recipe_improvement")
  if p.status == isPromoted and p.evaluation.caseId.len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ": promotion requires prior evaluation record", phase = "recipe_improvement")
  if p.status == isPromoted and not p.evaluation.distinctFromPilot:
    raise newFactoryError(fecValidationFailed,
      path & ": promotion requires evaluation on a case distinct from the pilot",
      phase = "recipe_improvement")
  if p.status == isPromoted and not p.evaluation.independentlyVerified:
    raise newFactoryError(fecValidationFailed,
      path & ": promotion requires independently verified evaluation",
      phase = "recipe_improvement")
