## Candidate local-delivery seal (nimfactory.local-delivery/0.1).
## Seal stages: inspected → executed → accepted → delivered.
## Pure contracts: no SDK / SQLite / HTTP.

import std/[json, strutils, tables]
import ./ids
import ./errors
import ./validate
import ./canonical

const
  LocalDeliverySchema* = "nimfactory.local-delivery/0.1"

type
  SealStage* = enum
    ssNone = "none"
    ssInspected = "inspected"
    ssExecuted = "executed"
    ssAccepted = "accepted"
    ssDelivered = "delivered"

  ## Mission materialization policy (M11 §2.3).
  ## build_and_verify → candidate + proof only; deliver_local_on_success → also
  ## materialize into the mandated destination after closure.
  DeliveryPolicy* = enum
    dpBuildAndVerify = "build_and_verify"
    dpDeliverLocalOnSuccess = "deliver_local_on_success"

  DiffEntry* = object
    path*: string
    obligationIds*: seq[string]
    stepId*: string
    change*: string             ## create | modify | delete
    beforeHash*: string
    afterHash*: string

  PreviewResult* = object
    ok*: bool
    command*: string
    exampleInput*: string
    stdoutText*: string
    stderrText*: string
    exitCode*: int
    oracleOk*: bool
    oracleOutput*: string
    runnerDir*: string
    treeHashAtPreview*: string
    budgetMicroUsd*: string     ## observed execution budget (may be "0" offline)

  LocalDeliveryState* = object
    schema*: string
    candidateId*: string
    candidateTreeRef*: string
    candidateTreeHash*: string
    baseTreeRef*: string
    baseTreeHash*: string
    seal*: SealStage
    inspectedAt*: string
    executedAt*: string
    acceptedAt*: string
    deliveredAt*: string
    diffs*: seq[DiffEntry]
    preview*: PreviewResult
    deliveredCommit*: string    ## git commit of controlled delivery (empty if none)
    deliveredBranch*: string
    priorDeliveryHash*: string  ## previous delivered tip for rollback
    priorDeliveryRef*: string
    userProtections*: JsonNode  ## untracked/dirty paths preserved at delivery/rollback
    fingerprint*: string

const
  DiffAllowed = ["path", "obligation_ids", "step_id", "change", "before_hash", "after_hash"]
  PreviewAllowed = [
    "ok", "command", "example_input", "stdout", "stderr", "exit_code",
    "oracle_ok", "oracle_output", "runner_dir", "tree_hash_at_preview",
    "budget_microusd"
  ]
  StateRequired = [
    "schema", "candidate_id", "candidate_tree_ref", "candidate_tree_hash", "seal"
  ]
  StateAllowed = [
    "schema", "candidate_id", "candidate_tree_ref", "candidate_tree_hash",
    "base_tree_ref", "base_tree_hash", "seal", "inspected_at", "executed_at",
    "accepted_at", "delivered_at", "diffs", "preview", "delivered_commit",
    "delivered_branch", "prior_delivery_hash", "prior_delivery_ref",
    "user_protections", "fingerprint"
  ]

proc parseSealStage*(s: string): SealStage =
  case s.strip().toLowerAscii
  of "none", "": ssNone
  of "inspected": ssInspected
  of "executed": ssExecuted
  of "accepted": ssAccepted
  of "delivered": ssDelivered
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown seal stage: " & s, phase = "local_delivery")

proc `$`*(s: SealStage): string =
  case s
  of ssNone: "none"
  of ssInspected: "inspected"
  of ssExecuted: "executed"
  of ssAccepted: "accepted"
  of ssDelivered: "delivered"

proc sealRank*(s: SealStage): int =
  case s
  of ssNone: 0
  of ssInspected: 1
  of ssExecuted: 2
  of ssAccepted: 3
  of ssDelivered: 4

proc parseDeliveryPolicy*(s: string): DeliveryPolicy =
  case s.strip().toLowerAscii
  of "", "build_and_verify", "build-and-verify", "build_verify":
    dpBuildAndVerify
  of "deliver_local_on_success", "deliver-local-on-success",
     "deliver_local", "materialize":
    dpDeliverLocalOnSuccess
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown delivery_policy: " & s, phase = "local_delivery")

proc `$`*(p: DeliveryPolicy): string =
  case p
  of dpBuildAndVerify: "build_and_verify"
  of dpDeliverLocalOnSuccess: "deliver_local_on_success"

proc diffEntryToJson*(d: DiffEntry): JsonNode =
  var obs = newJArray()
  for id in d.obligationIds: obs.add(%id)
  %*{
    "path": d.path,
    "obligation_ids": obs,
    "step_id": d.stepId,
    "change": d.change,
    "before_hash": d.beforeHash,
    "after_hash": d.afterHash
  }

proc diffEntryFromJson*(j: JsonNode): DiffEntry =
  if j.isNil or j.kind != JObject: return
  result.path = j{"path"}.getStr
  result.stepId = j{"step_id"}.getStr
  result.change = j{"change"}.getStr
  result.beforeHash = j{"before_hash"}.getStr
  result.afterHash = j{"after_hash"}.getStr
  result.obligationIds = @[]
  let arr = j{"obligation_ids"}
  if arr != nil and arr.kind == JArray:
    for x in arr: result.obligationIds.add(x.getStr)

proc previewToJson*(p: PreviewResult): JsonNode =
  %*{
    "ok": p.ok,
    "command": p.command,
    "example_input": p.exampleInput,
    "stdout": p.stdoutText,
    "stderr": p.stderrText,
    "exit_code": p.exitCode,
    "oracle_ok": p.oracleOk,
    "oracle_output": p.oracleOutput,
    "runner_dir": p.runnerDir,
    "tree_hash_at_preview": p.treeHashAtPreview,
    "budget_microusd": (if p.budgetMicroUsd.len > 0: p.budgetMicroUsd else: "0")
  }

proc previewFromJson*(j: JsonNode): PreviewResult =
  if j.isNil or j.kind != JObject: return
  result.ok = j{"ok"}.getBool(false)
  result.command = j{"command"}.getStr
  result.exampleInput = j{"example_input"}.getStr
  result.stdoutText = j{"stdout"}.getStr
  result.stderrText = j{"stderr"}.getStr
  result.exitCode = j{"exit_code"}.getInt
  result.oracleOk = j{"oracle_ok"}.getBool(false)
  result.oracleOutput = j{"oracle_output"}.getStr
  result.runnerDir = j{"runner_dir"}.getStr
  result.treeHashAtPreview = j{"tree_hash_at_preview"}.getStr
  result.budgetMicroUsd = j{"budget_microusd"}.getStr("0")

proc localDeliveryToJson*(s: LocalDeliveryState): JsonNode =
  var diffs = newJArray()
  for d in s.diffs: diffs.add(diffEntryToJson(d))
  result = %*{
    "schema": (if s.schema.len > 0: s.schema else: LocalDeliverySchema),
    "candidate_id": s.candidateId,
    "candidate_tree_ref": s.candidateTreeRef,
    "candidate_tree_hash": s.candidateTreeHash,
    "base_tree_ref": s.baseTreeRef,
    "base_tree_hash": s.baseTreeHash,
    "seal": $s.seal,
    "inspected_at": s.inspectedAt,
    "executed_at": s.executedAt,
    "accepted_at": s.acceptedAt,
    "delivered_at": s.deliveredAt,
    "diffs": diffs,
    "preview": previewToJson(s.preview),
    "delivered_commit": s.deliveredCommit,
    "delivered_branch": s.deliveredBranch,
    "prior_delivery_hash": s.priorDeliveryHash,
    "prior_delivery_ref": s.priorDeliveryRef,
    "user_protections": (if s.userProtections.isNil: newJObject() else: s.userProtections),
    "fingerprint": s.fingerprint
  }

proc localDeliveryFromJson*(j: JsonNode): LocalDeliveryState =
  if j.isNil or j.kind != JObject: return
  result.schema = j{"schema"}.getStr(LocalDeliverySchema)
  result.candidateId = j{"candidate_id"}.getStr
  result.candidateTreeRef = j{"candidate_tree_ref"}.getStr
  result.candidateTreeHash = j{"candidate_tree_hash"}.getStr
  result.baseTreeRef = j{"base_tree_ref"}.getStr
  result.baseTreeHash = j{"base_tree_hash"}.getStr
  result.seal = parseSealStage(j{"seal"}.getStr("none"))
  result.inspectedAt = j{"inspected_at"}.getStr
  result.executedAt = j{"executed_at"}.getStr
  result.acceptedAt = j{"accepted_at"}.getStr
  result.deliveredAt = j{"delivered_at"}.getStr
  result.diffs = @[]
  let diffs = j{"diffs"}
  if diffs != nil and diffs.kind == JArray:
    for d in diffs: result.diffs.add(diffEntryFromJson(d))
  result.preview = previewFromJson(j{"preview"})
  result.deliveredCommit = j{"delivered_commit"}.getStr
  result.deliveredBranch = j{"delivered_branch"}.getStr
  result.priorDeliveryHash = j{"prior_delivery_hash"}.getStr
  result.priorDeliveryRef = j{"prior_delivery_ref"}.getStr
  result.userProtections = j{"user_protections"}
  if result.userProtections.isNil: result.userProtections = newJObject()
  result.fingerprint = j{"fingerprint"}.getStr

proc localDeliveryFingerprint*(s: LocalDeliveryState): string =
  var copy = s
  copy.fingerprint = ""
  sha256Hex(canonicalJson(localDeliveryToJson(copy)))

proc validateLocalDelivery*(s: LocalDeliveryState; path = "local_delivery") =
  let j = localDeliveryToJson(s)
  requireObject(j, path)
  rejectUnknownKeys(j, StateAllowed, path)
  for req in StateRequired:
    if not j.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "local_delivery")
  if j{"schema"}.getStr != LocalDeliverySchema:
    raise newFactoryError(fecValidationFailed,
      path & " schema mismatch", phase = "local_delivery")
  let diffs = j{"diffs"}
  if diffs != nil and diffs.kind == JArray:
    for idx, d in diffs.getElems:
      rejectUnknownKeys(d, DiffAllowed, path & ".diffs[" & $idx & "]")
  let prev = j{"preview"}
  if prev != nil and prev.kind == JObject:
    rejectUnknownKeys(prev, PreviewAllowed, path & ".preview")
