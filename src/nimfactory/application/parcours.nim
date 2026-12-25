## Pure projection: engine RunStore events → Studio parcours stages.
## Origin assistant parcours (proposal → diff → review → result → resume) mapped onto
## existing nimfactory.event kinds. Never invents verdicts; never imports the SDK.

import std/[json, strutils, tables]

const
  StudioParcoursSchema* = "nimfactory.studio-parcours/v1"
  StageOrder* = ["proposition", "diff", "revue", "resultat", "reprise"]

proc stageLabel*(stage: string): string =
  case stage
  of "proposition": "Proposition"
  of "diff": "Diff"
  of "revue": "Revue"
  of "resultat": "Résultat"
  of "reprise": "Reprise"
  else: stage

proc classifyEventStage*(kind: string; payload: JsonNode = nil): string =
  ## Map a recorded engine event kind onto one Studio stage. Empty = unclassified.
  let k = kind.strip()
  case k
  of "project.created", "project.ask", "project.mandate":
    "proposition"
  of "project.revise", "project.reflection_exhausted", "confirm.responded",
     "step.reassigned":
    "revue"
  of "project.resume", "project.resumed", "project.pause_requested", "project.paused", "project.aborted",
     "lease.acquired", "lease.recovered":
    "reprise"
  of "project.step_running":
    "proposition"
  of "project.step_refused":
    "resultat"
  of "project.step":
    let verdict = if payload.isNil: "" else: payload{"verdict"}.getStr
    if verdict.len == 0:
      "resultat"
    elif verdict in ["done", "accepted", "verify_ok"]:
      "diff"
    elif verdict in ["verify_failed", "blocked", "recovery_exhausted",
                     "revise_plan_needed", "refused", "failed"]:
      "resultat"
    else:
      "resultat"
  else:
    if k.startsWith("project."):
      let tail = k[8 .. ^1]
      if tail in ["verify_failed", "blocked", "done", "failed", "interrupted",
                  "paused_after_step", "provider_unknown", "recovery_exhausted",
                  "revise_plan_needed", "lease_conflict", "stale_plan_version"]:
        "resultat"
      else:
        ""
    else:
      ""

proc eventPayload*(ev: JsonNode): JsonNode =
  if ev.isNil or ev.kind != JObject: return newJObject()
  let nested = ev{"payload"}
  if nested != nil and nested.kind == JObject: return nested
  ev

proc focusForStage*(stage, stepId: string; hasDiff, hasReceipt, revisePending: bool): JsonNode =
  ## Declares which Studio surface a click should open. Projection only — client applies it.
  var view = "workflows"
  var tab = ""
  var highlight = stage
  case stage
  of "proposition":
    view = "workflows"
    highlight = "proposal"
  of "diff":
    view = if hasDiff or stepId.len > 0: "code" else: "workflows"
    tab = "Diff"
    highlight = "diff"
  of "revue":
    view = if revisePending: "plan" else: "workflows"
    highlight = "revise"
  of "resultat":
    if hasReceipt:
      view = "code"
      tab = "Reçu"
    else:
      view = "workflows"
    highlight = "receipt"
  of "reprise":
    view = "workflows"
    highlight = "resume"
  else:
    discard
  result = %*{
    "view": view,
    "tab": tab,
    "step_id": stepId,
    "highlight": highlight
  }

proc buildStudioParcours*(events, steps, workflow, capabilities: JsonNode): JsonNode =
  ## Build a clickable parcours from snapshot fragments already projected by project_view.
  let evs = if events.isNil: newJArray() else: events
  let stepArr = if steps.isNil: newJArray() else: steps
  let wf = if workflow.isNil: newJObject() else: workflow
  let caps = if capabilities.isNil: newJObject() else: capabilities

  var stepIndex = initTable[string, JsonNode]()
  for s in stepArr.getElems:
    let id = s{"id"}.getStr
    if id.len > 0: stepIndex[id] = s

  let revisePending = caps{"revise_plan_pending"}.getBool or
                      caps{"recovery_exhausted"}.getBool
  let proposalText = wf{"engine_proposal"}.getStr
  let nextDecision = wf{"next_decision"}.getStr
  let lastVerdict = wf{"engine_verdict","last_verdict"}.getStr

  var present = initTable[string, bool]()
  for st in StageOrder: present[st] = false

  var items = newJArray()
  for ev in evs.getElems:
    let kind = ev{"kind"}.getStr
    let payload = eventPayload(ev)
    var stage = classifyEventStage(kind, payload)
    let stepId =
      if ev{"step_id"}.getStr.len > 0: ev{"step_id"}.getStr
      else: payload{"step_id"}.getStr
    var hasDiff = false
    var hasReceipt = false
    if stepId.len > 0 and stepIndex.hasKey(stepId):
      let st = stepIndex[stepId]
      let diffBody = st{"diff"}.getStr
      let readable = st{"readable_diff"}.getStr
      hasDiff = diffBody.len > 0 or readable.len > 0
      hasReceipt = st{"verify"} != nil
      # A successful step with a diff is the Diff stage; otherwise keep resultat.
      if stage == "diff" and not hasDiff and hasReceipt:
        stage = "resultat"
      elif kind == "project.step" and hasDiff and stage == "resultat" and
           payload{"verdict"}.getStr in ["done", "accepted", ""]:
        stage = "diff"
    if stage.len == 0: continue
    present[stage] = true
    let label = stageLabel(stage) & (if stepId.len > 0: " · " & stepId else: " · " & kind)
    items.add(%*{
      "seq": ev{"seq"}.getBiggestInt,
      "stage": stage,
      "kind": kind,
      "step_id": stepId,
      "label": label,
      "ts": ev{"ts"}.getStr,
      "verdict": payload{"verdict"}.getStr(ev{"verdict"}.getStr),
      "focus": focusForStage(stage, stepId, hasDiff, hasReceipt, revisePending)
    })

  # Surface sticky workflow states even without a matching recent event.
  if proposalText.len > 0 or nextDecision in ["ask", "revise_or_step"]:
    present["proposition"] = true
  if revisePending or nextDecision == "revise":
    present["revue"] = true
  if lastVerdict.len > 0:
    present["resultat"] = true
  if nextDecision in ["resume", "retry_step"] or lastVerdict in
     ["paused", "paused_after_step", "interrupted"]:
    present["reprise"] = true

  for s in stepArr.getElems:
    if s{"diff"}.getStr.len > 0 or s{"readable_diff"}.getStr.len > 0:
      present["diff"] = true
    if s{"verify"} != nil:
      present["resultat"] = true

  var current = ""
  if revisePending: current = "revue"
  elif nextDecision == "resume" or nextDecision == "retry_step": current = "reprise"
  elif lastVerdict == "verify_failed" or lastVerdict == "blocked": current = "resultat"
  elif nextDecision in ["step", "revise_or_step"] and proposalText.len > 0: current = "proposition"
  else:
    # last classified item
    if items.len > 0:
      current = items[items.len - 1]{"stage"}.getStr

  var stages = newJArray()
  for st in StageOrder:
    stages.add(%*{
      "id": st,
      "label": stageLabel(st),
      "present": present[st],
      "current": (st == current),
      "focus": focusForStage(st, wf{"active_step","id"}.getStr,
        present.getOrDefault("diff"), present.getOrDefault("resultat"), revisePending)
    })

  # Lightweight cockpit strip (origin cockpit_status_render concept, Studio fields only).
  let cockpit = %*{
    "mission": {
      "active": stepArr.len > 0,
      "timeline_status": (if current.len > 0: current else: nextDecision),
      "stop_reason": lastVerdict
    },
    "capability": {
      "worker_active": caps{"worker_active"}.getBool,
      "revise_pending": revisePending,
      "commands": caps{"commands"}
    },
    "proposal": proposalText
  }

  # Patch observability summary over Studio step/confirm state (origin patch_observability).
  var patch = %*{
    "has_patch_proposal": present.getOrDefault("diff"),
    "diff_preview": "",
    "patch_review_decision": (if revisePending: "revise_required" else: "none"),
    "approval_required": revisePending,
    "test_status": "none",
    "warnings": newJArray()
  }
  for s in stepArr.getElems:
    let body = if s{"diff"}.getStr.len > 0: s{"diff"}.getStr else: s{"readable_diff"}.getStr
    if body.len > 0:
      patch["has_patch_proposal"] = %true
      patch["diff_preview"] = %(if body.len > 1000: body[0 .. 999] & "\n... [TRUNCATED]" else: body)
      if s{"verify"} != nil:
        patch["test_status"] = %(if s{"verify","ok"}.getBool: "passed" else: "failed")
      break

  result = %*{
    "schema": StudioParcoursSchema,
    "stages": stages,
    "current": current,
    "items": items,
    "cockpit": cockpit,
    "patch": patch
  }
