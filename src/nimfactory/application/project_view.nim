## Read model for project observation. The CLI and Studio use the same transaction.
import std/[json, os, strutils]
import nimfactory/contracts/ports
import nimfactory/application/parcours
import nimfactory/project/[types, delivery, tree_id, local_delivery]

const RecentEventLimit* = 100
type ProjectMissing* = object of CatchableError

proc allowedFields(node: JsonNode; keys: openArray[string]): JsonNode =
  result = newJObject()
  for key in keys:
    let value = node{key}
    if value != nil:
      result[key] = value

proc mergeAccountingKind(a, b: string): string =
  if a == "unknown" or b == "unknown": return "unknown"
  if a == "estimated" or b == "estimated": return "estimated"
  if a == "reported" or b == "reported": return "reported"
  "none"

proc unknownUsage(): JsonNode =
  %*{"calls": newJNull(), "total_tokens": newJNull(),
     "cost_microusd": "unknown", "accounting_kind": "unknown"}

proc usageTableView(node: JsonNode): JsonNode =
  ## Null counters and unknown prices must survive both partial and empty history.
  result = newJObject()
  result["_total"] = unknownUsage()
  if node.isNil or node.kind != JObject or node.len == 0: return
  const counters = ["calls", "prompt_tokens", "completion_tokens",
                    "cached_tokens", "reasoning_tokens", "total_tokens"]
  var totals: array[counters.len, int64]
  var missing: array[counters.len, bool]
  var totalMicro = 0'i64
  var mergedKind = "none"
  var count = 0
  for role, roll in node.pairs:
    # Old receipts may only carry an explicit aggregate. Never count it twice.
    if role == "_total" and node.len > 1: continue
    if roll.isNil or roll.kind != JObject:
      mergedKind = "unknown"
      for i in 0..<missing.len: missing[i] = true
      continue
    inc count
    let item = allowedFields(roll, ["prompt_tokens", "completion_tokens",
      "cached_tokens", "reasoning_tokens", "total_tokens", "calls",
      "estimated_usd", "cost_microusd", "accounting_kind", "provider", "model"])
    let pt = roll{"prompt_tokens"}.getBiggestInt(-1)
    let ct = roll{"completion_tokens"}.getBiggestInt(-1)
    if not item.hasKey("total_tokens") and pt >= 0 and ct >= 0 and pt <= high(int64) - ct:
      item["total_tokens"] = %(pt + ct)
    for i, key in counters:
      let value = item{key}.getBiggestInt(-1)
      if value < 0 or value > high(int64) - totals[i]:
        missing[i] = true
        item[key] = newJNull()
      else:
        totals[i] += value
    var kind = roll{"accounting_kind"}.getStr
    var micro = -1'i64
    if kind != "unknown":
      if roll.hasKey("cost_microusd"):
        let raw = roll{"cost_microusd"}.getStr
        if raw.len > 0 and raw.allCharsInSet(Digits):
          try: micro = parseBiggestInt(raw)
          except ValueError: discard
      elif roll{"estimated_usd"} != nil and roll["estimated_usd"].kind in {JInt, JFloat}:
        let usd = roll["estimated_usd"].getFloat
        if usd >= 0 and usd < float(high(int64)) / 1_000_000.0:
          micro = int64(usd * 1_000_000.0 + 0.5)
          kind = "estimated"
    if micro < 0:
      kind = "unknown"
    elif kind.len == 0:
      kind = "estimated"
    item["cost_microusd"] = %(if micro < 0: "unknown" else: $micro)
    item["accounting_kind"] = %kind
    if micro < 0 or micro > high(int64) - totalMicro:
      mergedKind = "unknown"
    else:
      totalMicro += micro
    mergedKind = mergeAccountingKind(mergedKind, kind)
    result[role] = item
  if count == 0: return
  let total = unknownUsage()
  for i, key in counters:
    total[key] = if missing[i]: newJNull() else: %totals[i]
  if mergedKind in ["estimated", "reported"]:
    total["cost_microusd"] = %($totalMicro)
    total["accounting_kind"] = %mergedKind
    total["estimated_usd"] = %(float(totalMicro) / 1_000_000.0)
  result["_total"] = total

proc attachTaskUsage(row, tasks: JsonNode) =
  let id = row{"id"}.getStr(row{"node_id"}.getStr)
  if id.len == 0: return
  row["id"] = %id
  let measured = tasks{id, "_total"}
  if measured != nil:
    row["usage"] = measured
  else:
    let usage = unknownUsage()
    # Typed executions can have a real observation without a per-role table.
    # An unqualified zero on a pending topology node is a placeholder.
    let raw = row{"cost_microusd"}.getStr
    if row{"accounting_kind"}.getStr != "unknown" and raw.len > 0 and raw.allCharsInSet(Digits) and
       (raw != "0" or row{"accounting_kind"}.getStr in ["reported", "estimated"]):
      usage["cost_microusd"] = %raw
      usage["accounting_kind"] = %row{"accounting_kind"}.getStr("observed")
    row["usage"] = usage
  row["cost_microusd"] = row["usage"]["cost_microusd"]

proc projectStepView(step: JsonNode): JsonNode =
  result = allowedFields(step, ["id", "title", "status", "depends_on",
    "mandate_key", "assigned_role", "assigned_to", "criteria",
    "group_path", "target_files", "task_goal", "execution_mode", "agent_profile"])
  let detail = step{"result"}
  result["provider"] = allowedFields(detail{"provider_attempt"},
    ["status", "route", "model", "message"])
  result["change"] = allowedFields(detail{"apply"},
    ["target_file", "after_hash", "ok", "message"])
  for key in ["accepted_tree_ref", "accepted_tree_hash", "readable_diff", "refuse_code",
              "decision", "recovery_reason", "via_recovery"]:
    if detail{key} != nil:
      result[key] = detail[key]
  ## Studio IDE tab reads `diff`; engine stores `readable_diff`. Expose both.
  if result{"readable_diff"} != nil and result{"diff"} == nil:
    result["diff"] = result["readable_diff"]
  elif result{"diff"} != nil and result{"readable_diff"} == nil:
    result["readable_diff"] = result["diff"]
  if detail{"verify"} != nil:
    result["verify"] = allowedFields(detail["verify"],
      ["ok", "kind", "message", "compile_exit", "criteria", "controls", "details",
       "check_results", "served_tree"])
  ## Prefer project-supplied controls; fall back to check_results / compile_exit.
  var controls = newJArray()
  var outputIncorrect = false
  if detail{"verify"} != nil:
    let v = detail["verify"]
    let direct = v{"controls"}
    let projectControls =
      if direct != nil and direct.kind == JArray: direct.getElems
      else: v{"details","controls"}.getElems
    if projectControls.len > 0:
      for c in projectControls:
        let status = c{"status"}.getStr
        let ok =
          if status.len > 0: status == "passed"
          else: c{"ok"}.getBool(false)
        var observation = c{"observation"}
        if observation == nil or observation.kind == JNull:
          observation = c{"observations"}
        var item = %*{
          "name": c{"name"}.getStr,
          "ok": ok,
          "status": if status.len > 0: status
                    else: (if ok: "passed" else: "failed"),
          "message": c{"message"}.getStr,
          "observation": if observation != nil: observation else: newJNull()
        }
        if item{"message"}.getStr.len == 0:
          item["message"] = %observation.getStr
        controls.add(item)
        if item{"status"}.getStr == "failed":
          outputIncorrect = true
        elif item{"status"}.getStr == "not_run":
          discard  ## identifiable in UI; not a proof
    else:
      let crs = v{"check_results"}
      if crs != nil and crs.kind == JArray and crs.len > 0:
        for cr in crs:
          let st = cr{"status"}.getStr("")
          let outc = cr{"outcome"}.getStr("")
          let ok = st == "executed" and outc == "pass"
          controls.add(%*{
            "name": cr{"check_id"}.getStr(""),
            "ok": ok,
            "status": (if ok: "passed" elif st == "not_executed": "unexecuted" else: "failed"),
            "message": cr{"diagnostic"}.getStr("")
          })
          if not ok and st != "not_executed":
            outputIncorrect = true
      elif v{"compile_exit"} != nil:
        controls.add(%*{"name": "compile", "exit": v{"compile_exit"}.getInt,
                        "ok": v{"compile_exit"}.getInt == 0,
                        "status": if v{"compile_exit"}.getInt == 0: "passed" else: "failed"})
    if v{"served_tree"} != nil:
      result["served_tree"] = v["served_tree"]
    elif v{"details","served_tree"} != nil:
      result["served_tree"] = v{"details","served_tree"}
  if detail{"apply","ok"} != nil:
    controls.add(%*{"name": "apply", "ok": detail{"apply","ok"}.getBool,
                    "status": if detail{"apply","ok"}.getBool: "passed" else: "failed",
                    "message": detail{"apply","message"}.getStr,
                    "observation": %*{
                      "target_file": detail{"apply","target_file"}.getStr,
                      "before_hash": detail{"apply","before_hash"}.getStr,
                      "after_hash": detail{"apply","after_hash"}.getStr,
                      "route": detail{"provider_attempt","route"}.getStr
                    }})
  if controls.len > 0:
    result["controls_executed"] = controls
  if outputIncorrect:
    result["output_incorrect"] = %true
  ## Diff origin + previewed tree for the three user questions.
  result["change_origin"] = %*{
    "route": detail{"provider_attempt","route"}.getStr,
    "target_file": detail{"apply","target_file"}.getStr,
    "before_hash": detail{"apply","before_hash"}.getStr,
    "after_hash": detail{"apply","after_hash"}.getStr,
    "decision": detail{"decision"}.getStr
  }
  let proof = detail{"accepted_tree_hash"}.getStr.len > 0 and
              step{"status"}.getStr == "done"
  result["has_proof"] = %proof

proc projectCapabilities(doc: JsonNode; executionActive: bool): JsonNode =
  var commands = newJArray()
  let next = doc{"next_action"}.getStr
  let version = doc{"current_plan_version"}.getInt
  let pendingRevise = doc{"revise_plan_pending"}.getBool
  let exhausted = doc{"recovery_exhausted"}.getBool
  let pausePending = doc{"pause_requested"}.getBool
  let isPaused = doc{"paused"}.getBool and not pausePending
  let isAborted = doc{"aborted"}.getBool
  let lastVerdict = doc{"last_verdict"}.getStr
  var running = false
  for step in doc{"steps"}.getElems:
    if step{"status"}.getStr in ["running", "interrupted"]:
      running = true
      break
  commands.add(%"create_project")
  let hasTyped =
    doc{"typed_recipe"} != nil and doc{"typed_recipe"}.kind == JObject
  let qStatus = doc{"qualified_execution","status"}.getStr
  if not isAborted:
    commands.add(%"attach_typed_recipe")
  if hasTyped and not isAborted:
    if qStatus == "blocked_framing" or next == "clarify_framing":
      commands.add(%"clarify_framing")
    if qStatus == "ready" or next == "publish_revision":
      commands.add(%"publish_revision")
  if version == 0 and not isAborted:
    commands.add(%"ask_plan")
  if (version >= 1 or doc{"objective"}.getStr.len > 0) and not isAborted:
    commands.add(%"run")
  if version >= 1 and not isAborted and not pendingRevise and not exhausted:
    commands.add(%"pause_after_step")
  if version >= 1 and not isAborted:
    commands.add(%"pause")
    commands.add(%"revise_plan")
    commands.add(%"reassign_step")
    commands.add(%"abort")
    commands.add(%"confirm_response")
    if doc{"pending_human_gates"}.getElems.len > 0 or isPaused or
       lastVerdict in ["paused", "paused_after_step"]:
      commands.add(%"approve_step")
      commands.add(%"reject_step")
  ## M10 Lot D / M11 §5.1.5: delivery actions gated by seal / candidate presence.
  let seal = doc{"local_delivery","seal"}.getStr
  let ld = doc{"local_delivery"}
  let hasCandidate =
    ld != nil and ld.kind == JObject and
    (ld{"candidate_tree"}.getStr.len > 0 or
     ld{"candidate_tree_ref"}.getStr.len > 0 or
     ld{"candidate_hash"}.getStr.len > 0 or
     ld{"candidate_tree_hash"}.getStr.len > 0 or
     (ld{"diffs"} != nil and ld{"diffs"}.kind == JArray and ld{"diffs"}.len > 0))
  var disabled = newJArray()
  if not isAborted:
    commands.add(%"inspect_candidate")
    ## Start of delivery funnel always discoverable; later steps need a candidate.
    for action in ["preview_candidate", "accept_candidate", "deliver_local", "rollback_local"]:
      let allowed = case action
        of "preview_candidate": hasCandidate and seal in ["inspected", "executed"]
        of "accept_candidate": hasCandidate and seal == "executed"
        of "deliver_local": hasCandidate and seal == "accepted"
        else: hasCandidate and seal == "delivered"
      if allowed and not running: commands.add(%action)
      else: disabled.add(%*{"name": action, "reason": "sceau candidat ou état du moteur insuffisant"})
    commands.add(%"compare_tracks")
    commands.add(%"promote_recipe")
    commands.add(%"invalidate_convention")
    commands.add(%"save_workflow_draft")
    let draft = doc{"workflow_draft"}
    if draft != nil and draft.kind == JObject and draft{"validation_ok"}.getBool(false) and
       draft{"draft_hash"}.getStr.len > 0 and draft{"base_plan_version"}.getInt(-1) == version and not running:
      commands.add(%"publish_workflow_draft")
    else:
      disabled.add(%*{"name": "publish_workflow_draft",
                      "reason": "brouillon absent ou invalide"})
    let hasEditTarget =
      (doc{"local_delivery","candidate_tree_ref"}.getStr.len > 0) or
      (doc{"local_delivery","candidate_tree"}.getStr.len > 0) or
      (doc{"accepted_tree_ref"}.getStr.len > 0)
    if hasEditTarget and seal != "delivered" and not running:
      commands.add(%"edit_candidate_file")
    else:
      disabled.add(%*{"name": "edit_candidate_file",
                      "reason": "aucun arbre candidat"})
  if version >= 1 and not isAborted and
     (isPaused or next in ["resume", "retry_step"] or running or
      lastVerdict in ["interrupted", "paused", "paused_after_step", "provider_unknown",
                      "step_approved"] or
      (next in ["step", "revise_or_step"] and next != "done")):
    commands.add(%"resume")
  if isPaused or pausePending or executionActive:
    var available = newJArray()
    for action in commands:
      # After process loss a pending request can be explicitly confirmed
      # once the leases expire. Never present an interruption as a live worker.
      if action.getStr in ["run", "pause_after_step"] or
         (action.getStr == "pause" and (isPaused or (pausePending and executionActive))) or
         (action.getStr == "resume" and (pausePending or executionActive)) or
         (pausePending and action.getStr in ["approve_step", "reject_step"]):
        disabled.add(%*{"name": action, "reason": "exécution active ou pause en cours"})
      else: available.add(action)
    commands = available
  if deliveryEffectPending(doc{"delivery_effect"}):
    for action in commands:
      disabled.add(%*{"name": action.getStr, "reason": "réconciliation de livraison requise"})
    commands = newJArray()
    if not isAborted:
      commands.add(%"reconcile_delivery")
      if doc{"delivery_effect","recovery_version"}.getInt == 1 and
         doc{"delivery_effect","phase"}.getStr in ["delta_ready", "applying", "restoring_preimage"]:
        commands.add(%"restore_delivery")
  result = %*{
    "commands": commands,
    "disabled_commands": disabled,
    "revise_plan_pending": pendingRevise,
    "revise_plan_reason": doc{"revise_plan_reason"}.getStr,
    "revise_plan_step_id": doc{"revise_plan_step_id"}.getStr,
    "revise_plan_at_version": doc{"revise_plan_at_version"}.getInt,
    "recovery_exhausted": exhausted,
    "recovery_exhausted_reason": doc{"recovery_exhausted_reason"}.getStr,
    "recovery_exhausted_step_id": doc{"recovery_exhausted_step_id"}.getStr,
    "worker_active": executionActive
  }

proc workflowStatus(doc: JsonNode; steps: JsonNode): JsonNode =
  var active = newJNull()
  var awaiting = newJArray()
  var obtained = newJArray()
  for step in steps:
    let st = step{"status"}.getStr
    if st in ["running", "interrupted", "blocked"]:
      if active.kind == JNull: active = step
    if st == "pending":
      awaiting.add(%*{
        "id": step{"id"}.getStr,
        "title": step{"title"}.getStr
      })
    if step{"has_proof"}.getBool:
      obtained.add(%*{
        "id": step{"id"}.getStr,
        "title": step{"title"}.getStr,
        "file": step{"change","target_file"}.getStr,
        "tree": step{"accepted_tree_hash"}.getStr,
        "verify": step{"verify","message"}.getStr
      })
  if active.kind == JNull:
    ## After verify_failed the step returns to pending but remains the focus.
    let last = doc{"last_verdict"}.getStr
    if last in ["verify_failed", "blocked", "recovery_exhausted", "revise_plan_needed"]:
      for step in steps:
        if step{"status"}.getStr == "pending" and
           (step{"verify"} != nil or step{"refuse_code"}.getStr.len > 0 or
            step{"controls_executed"} != nil):
          active = step
          break
    if active.kind == JNull:
      for step in steps:
        if step{"status"}.getStr == "pending":
          active = step
          break
  let next = doc{"next_action"}.getStr
  var decision = next
  if doc{"revise_plan_pending"}.getBool:
    decision = "revise"
  elif doc{"recovery_exhausted"}.getBool:
    decision = "revise"
  elif doc{"last_verdict"}.getStr == "verify_failed":
    decision = "blocked"
  var outputIncorrect = false
  var incorrectDetail = ""
  if active.kind != JNull and active{"output_incorrect"}.getBool:
    outputIncorrect = true
    incorrectDetail = active{"verify","message"}.getStr
  elif active.kind != JNull:
    for c in active{"controls_executed"}.getElems:
      if c{"message"}.getStr.contains("non vide"):
        outputIncorrect = true
        incorrectDetail = c{"message"}.getStr & " · " & active{"verify","message"}.getStr
        break
  let proposal =
    if doc{"revise_plan_pending"}.getBool: doc{"revise_plan_reason"}.getStr
    elif doc{"recovery_exhausted"}.getBool: doc{"recovery_exhausted_reason"}.getStr
    elif doc{"blocked_reason"}.getStr.len > 0: doc{"blocked_reason"}.getStr
    else: doc{"last_verdict"}.getStr
  ## Conduct after failure: which command the pilot can take next.
  var afterFailure = newJArray()
  if doc{"last_verdict"}.getStr in
     ["verify_failed", "blocked", "recovery_exhausted", "revise_plan_needed"] or
     doc{"revise_plan_pending"}.getBool or doc{"recovery_exhausted"}.getBool:
    if doc{"revise_plan_pending"}.getBool or doc{"recovery_exhausted"}.getBool:
      afterFailure.add(%"revise_plan")
    afterFailure.add(%"resume")
    afterFailure.add(%"pause_after_step")
  result = %*{
    "objective": doc{"objective"}.getStr,
    "active_step": if active.kind == JNull: newJNull() else: %*{
      "id": active{"id"}.getStr,
      "title": active{"title"}.getStr,
      "status":
        if doc{"last_verdict"}.getStr == "verify_failed" and
           active{"status"}.getStr == "pending": "blocked"
        else: active{"status"}.getStr
    },
    "obtained_proofs": obtained,
    "awaiting_verification": awaiting,
    "next_decision": decision,
    "blocked_reason": doc{"blocked_reason"}.getStr,
    "engine_proposal": proposal,
    "after_failure": afterFailure,
    "engine_verdict": %*{
      "last_verdict": doc{"last_verdict"}.getStr,
      "next_action": next,
      "proposal": proposal,
      "output_incorrect": outputIncorrect,
      "incorrect_detail": incorrectDetail,
      "after_failure": afterFailure
    }
  }

proc projectView(doc: JsonNode; executionActive: bool): JsonNode =
  result = allowedFields(doc, ["project_id", "objective", "refinements",
    "current_plan_version", "last_verdict", "next_action", "blocked_reason",
    "accepted_step_id", "accepted_tree_hash",
    "paused", "pause_requested", "aborted", "abort_reason",
    "confirmations", "pending_confirmations",
    "human_gates", "pending_human_gates"])
  if not result.hasKey("paused"): result["paused"] = %false
  if not result.hasKey("pause_requested"): result["pause_requested"] = %false
  if result{"pause_requested"}.getBool: result["paused"] = %false
  if not result.hasKey("aborted"): result["aborted"] = %false
  if not result.hasKey("abort_reason"): result["abort_reason"] = %""
  if not result.hasKey("confirmations"): result["confirmations"] = newJArray()
  if not result.hasKey("pending_confirmations"): result["pending_confirmations"] = newJArray()
  if not result.hasKey("human_gates"): result["human_gates"] = newJArray()
  if not result.hasKey("pending_human_gates"): result["pending_human_gates"] = newJArray()
  result["schema"] = %"nimfactory.studio/v1"
  result["capabilities"] = projectCapabilities(doc, executionActive)
  result["usage_by_role"] = usageTableView(doc{"usage_by_role"})
  result["cost"] = result["usage_by_role"]{"_total"}
  if deliveryEffectPending(doc{"delivery_effect"}):
    result["delivery_effect"] = allowedFields(doc{"delivery_effect"},
      ["effect_id", "operation", "phase", "plan_version", "applied_count",
       "command_id", "recovery_version"])
  ## Per-task cost: each task maps roles → rollups (+ `_total` when present).
  result["usage_by_task"] = newJObject()
  let byTask = doc{"usage_by_task"}
  if not byTask.isNil and byTask.kind == JObject:
    for taskId, roles in byTask.pairs:
      result["usage_by_task"][taskId] = usageTableView(roles)
  result["steps"] = newJArray()
  for step in doc{"steps"}.getElems:
    result["steps"].add(projectStepView(step))
  result["workflow"] = workflowStatus(doc, result["steps"])
  result["optional_questions"] = optionalFraming(docFromJson(doc))
  result["plan_versions"] = newJArray()
  for plan in doc{"plan_versions"}.getElems:
    var item = allowedFields(plan, ["version", "summary", "hypothesis"])
    item["steps"] = newJArray()
    for step in plan{"steps"}.getElems:
      item["steps"].add(allowedFields(step, ["id", "title", "depends_on", "criteria",
        "group_path", "target_files", "task_goal", "execution_mode", "agent_profile"]))
    result["plan_versions"].add(item)
  ## M9 Lot 3: typed recipe + qualified execution for Studio (nodes, deps, mandate…).
  let tr = doc{"typed_recipe"}
  if tr != nil and tr.kind == JObject:
    result["typed_recipe"] = tr
  let qe = doc{"qualified_execution"}
  if qe != nil and qe.kind == JObject:
    result["qualified_execution"] = qe
    result["recipe_nodes"] = if qe{"observations"} == nil: newJArray() else: qe["observations"].copy()
    if result{"recipe_nodes"} == nil or result{"recipe_nodes"}.kind != JArray:
      result["recipe_nodes"] = newJArray()
    ## Prefer topology-enriched nodes when present under qualified_execution.
    let topo = qe{"topology"}
    if topo != nil and topo.kind == JArray:
      var nodes = newJArray()
      var obsBy = newJObject()
      let obsArr = qe{"observations"}
      if obsArr != nil and obsArr.kind == JArray:
        for o in obsArr:
          obsBy[o{"node_id"}.getStr] = o
      for t in topo:
        let id = t{"id"}.getStr
        var item = %*{
          "id": id,
          "kind": t{"kind"}.getStr,
          "depends_on": t{"depends_on"},
          "title": id,
          "status": "pending",
          "mandate_goal": "",
          "tool_calls": newJArray(),
          "diff": "",
          "evidence": newJArray(),
          "cost_microusd": "unknown",
          "stop_reason": ""
        }
        if tr != nil and tr{"nodes"}.kind == JArray:
          for n in tr["nodes"]:
            if n{"id"}.getStr == id:
              item["title"] = n{"title"}
              item["mandate"] = n{"mandate"}
              item["mandate_goal"] = %n{"mandate","goal"}.getStr
              item["limits"] = n{"limits"}
              item["needs_specialist"] = n{"needs_specialist"}
              item["hypothesis"] = n{"hypothesis"}
              item["framing_questions"] = n{"framing_questions"}
              break
        if obsBy.hasKey(id):
          let o = obsBy[id]
          item["status"] = o{"status"}
          item["tool_calls"] = o{"tool_calls"}
          item["diff"] = o{"diff"}
          item["evidence"] = o{"evidence"}
          for field in ["cost_microusd", "accounting_kind"]:
            if o{field} != nil: item[field] = o[field]
          item["stop_reason"] = o{"stop_reason"}
          item["mandate_goal"] = o{"mandate_goal"}
        ## M11 §5.1.1: merge fresher persisted step execution into topology nodes.
        for stepView in result{"steps"}:
          if stepView{"id"}.getStr != id: continue
          let stepStatus = stepView{"status"}.getStr
          if stepStatus.len > 0 and stepStatus != "pending":
            item["status"] = %stepStatus
          for key in ["accepted_tree_ref", "accepted_tree_hash", "readable_diff",
                      "diff", "refuse_code", "change", "controls_executed",
                      "verify", "provider", "has_proof", "served_tree",
                      "change_origin", "decision"]:
            if stepView{key} != nil:
              item[key] = stepView[key]
          if item{"title"}.getStr.len == 0 or item{"title"}.getStr == id:
            let st = stepView{"title"}.getStr
            if st.len > 0: item["title"] = %st
          break
        nodes.add(item)
      result["recipe_nodes"] = nodes
    ## Even without topology, overlay step execution onto observation nodes.
    if result{"recipe_nodes"} != nil and result{"recipe_nodes"}.kind == JArray:
      for item in result["recipe_nodes"]:
        let id = item{"id"}.getStr
        if id.len == 0: continue
        for stepView in result{"steps"}:
          if stepView{"id"}.getStr != id: continue
          let stepStatus = stepView{"status"}.getStr
          if stepStatus.len > 0 and
             (item{"status"}.getStr in ["", "pending"] or stepStatus != "pending"):
            item["status"] = %stepStatus
          for key in ["accepted_tree_ref", "accepted_tree_hash", "readable_diff",
                      "diff", "refuse_code", "change", "controls_executed",
                      "verify", "provider", "has_proof", "served_tree",
                      "change_origin", "decision"]:
            if stepView{key} != nil:
              item[key] = stepView[key]
          break
    result["stop_reason"] = qe{"stop_reason"}
    result["retained_hypothesis"] = qe{"retained_hypothesis"}
    result["framing_questions"] = qe{"framing_questions"}
    result["qualify_status"] = qe{"status"}
    ## M9 Lot 4: race receipt + recipe improvement (evaluation projection only).
    if qe{"race_receipt"} != nil and qe{"race_receipt"}.kind == JObject:
      result["race_receipt"] = qe{"race_receipt"}
    if qe{"recipe_improvement"} != nil and qe{"recipe_improvement"}.kind == JObject:
      result["recipe_improvement"] = qe{"recipe_improvement"}
  for key in ["steps", "recipe_nodes"]:
    for row in result{key}.getElems:
      if row.kind == JObject: attachTaskUsage(row, result["usage_by_task"])
  ## M11 §5.1.2 / §5.1.4: workspace roots + resumable create→plan intent.
  let cwd = doc{"cwd"}.getStr
  let worktree = doc{"worktree"}.getStr
  result["cwd"] = %cwd
  result["worktree"] = %worktree
  let candidateRef =
    if doc{"local_delivery","candidate_tree"}.getStr.len > 0:
      doc{"local_delivery","candidate_tree"}.getStr
    elif doc{"local_delivery","candidate_tree_ref"}.getStr.len > 0:
      doc{"local_delivery","candidate_tree_ref"}.getStr
    elif doc{"accepted_tree_ref"}.getStr.len > 0: doc{"accepted_tree_ref"}.getStr
    else: doc{"tooled_candidate","candidate_root"}.getStr
  let candidateHash =
    if doc{"local_delivery","candidate_hash"}.getStr.len > 0:
      doc{"local_delivery","candidate_hash"}.getStr
    elif doc{"local_delivery","candidate_tree_hash"}.getStr.len > 0:
      doc{"local_delivery","candidate_tree_hash"}.getStr
    elif doc{"accepted_tree_hash"}.getStr.len > 0: doc{"accepted_tree_hash"}.getStr
    else: doc{"tooled_candidate","candidate_tree_hash"}.getStr
  if doc{"candidate_history"} != nil:
    result["candidate_history"] = doc{"candidate_history"}
  if doc{"tooled_candidate"} != nil:
    result["tooled_candidate"] = doc{"tooled_candidate"}
  result["workspace"] = %*{
    "source": cwd,
    "candidate_ref": candidateRef,
    "candidate_hash": candidateHash,
    "destination": worktree,
    "worktree": worktree
  }
  let intendedCoder = doc{"coder_mode"}.getStr
  let actualCoder =
    if doc{"tooled_candidate","session_continuity"}.getStr.len > 0:
      doc{"tooled_candidate","session_continuity"}.getStr
    else: intendedCoder
  result["coder_mode_intended"] = %intendedCoder
  result["coder_mode_actual"] = %actualCoder
  if result{"current_plan_version"}.getInt == 0 and
     result{"next_action"}.getStr == "ask" and
     result{"objective"}.getStr.len > 0 and not result{"aborted"}.getBool:
    result["pending_intent"] = %*{
      "kind": "ask_plan",
      "objective": result{"objective"}.getStr,
      "project_id": result{"project_id"}.getStr
    }
  if doc{"workflow_draft"} != nil and doc{"workflow_draft"}.kind == JObject:
    result["workflow_draft"] = doc{"workflow_draft"}
    result["draft_revision"] = doc{"workflow_draft","draft_revision"}
    result["draft_validation_ok"] = doc{"workflow_draft","validation_ok"}
    result["draft_invalid_edges"] = doc{"workflow_draft","invalid_edges"}
  ## M10 Lot D / M11 §2.3: local delivery seal + policy + catalog memory.
  let pol = doc{"delivery_policy"}.getStr("build_and_verify")
  result["delivery_policy"] = %(if pol.len > 0: pol else: "build_and_verify")
  if doc{"local_delivery"} != nil and doc{"local_delivery"}.kind == JObject:
    result["local_delivery"] = doc{"local_delivery"}
    result["delivery_seal"] = doc{"local_delivery","seal"}
    if doc{"local_delivery","seal"}.getStr == "none" and
       doc{"local_delivery","user_protections","user_edit"} != nil:
      result["delivery_seal"] = %"user_edited"
    result["delivery_diffs"] = doc{"local_delivery","diffs"}
    let seal = doc{"local_delivery","seal"}.getStr
    ## Distinguish build_and_verify success (done, candidate only) from
    ## deliver_local_on_success materialization (seal delivered).
    result["candidate_only"] = %(seal != "delivered" and
      doc{"last_verdict"}.getStr in ["done", "verified", ""])
    result["materialized_local"] = %(seal == "delivered")
  if doc{"catalog_memory"} != nil and doc{"catalog_memory"}.kind == JObject:
    result["catalog_memory"] = doc{"catalog_memory"}
    var activeConv = newJArray()
    for c in doc{"catalog_memory","conventions"}:
      if c{"active"}.getBool(false):
        activeConv.add(c)
    result["active_conventions"] = activeConv
  ## M10 A1: requirements + delivery freshness — same projection as status/CLI.
  try:
    let pdoc = docFromJson(doc)
    let reqs = buildActiveRequirements(pdoc)
    result["requirements"] = activeRequirementsToJson(reqs)
    result["revision_id"] = %reqs.revisionId
    let tip = pdoc.acceptedTreeRef
    let tipHash = pdoc.acceptedTreeHash
    if tip.len > 0 and tipHash.len > 0:
      result["proof_tree_hash"] = %tipHash
      result["accepted_tree_ref"] = %tip
      if dirExists(tip):
        let live = treeFingerprint(tip)
        result["files_current_hash"] = %live
        result["proof_freshness"] = %(if live == tipHash: "fresh" else: "stale")
        let sealedDone = pdoc.lastVerdict in ["done", "delivered_local", "delivery_pending"]
        result["current_verdict_valid"] = %(live == tipHash and sealedDone)
        let delSeal = pdoc.localDelivery{"seal"}.getStr("")
        ## candidate_only: proven but not yet materialized into cwd.
        result["candidate_only"] = %(delSeal != "delivered" and
          (pdoc.lastVerdict != "delivered_local"))
        result["materialized_local"] = %(delSeal == "delivered" or
          pdoc.lastVerdict == "delivered_local")
      else:
        result["proof_freshness"] = %"absent"
        result["current_verdict_valid"] = %false
        result["candidate_only"] = %true
    else:
      result["proof_freshness"] = %"absent"
      result["current_verdict_valid"] = %false
      result["candidate_only"] = %true
  except CatchableError:
    result["requirements"] = %*{
      "schema": "nimfactory.active-requirements/0.1",
      "revision_id": "plan_v" & $doc{"current_plan_version"}.getInt,
      "plan_version": doc{"current_plan_version"}.getInt,
      "explicit_obligations": newJArray(),
      "framing_assumptions": newJArray(),
      "files_likely": newJArray(),
      "step_likely_files": newJArray()
    }
  # The same projection as CLI; override legacy seal-only inference.
  for k, v in deliveryProjection(docFromJson(doc)): result[k] = v
  if result{"delivery_status"}.getStr in ["delivery_stale", "delivered_preview_only", "delivery_reconciliation_required"]:
    result["current_verdict_valid"] = %false
  ## Parcours filled after events are attached (see readProjectView).

proc bootstrapProjectView*(projectId: string; objective = ""): JsonNode =
  ## Empty project shell for « Nouveau projet → demande → aperçu local ».
  result = %*{
    "schema": "nimfactory.studio/v1",
    "project_id": projectId,
    "objective": objective,
    "refinements": newJArray(),
    "current_plan_version": 0,
    "last_verdict": "",
    "next_action": "ask",
    "blocked_reason": "",
    "accepted_step_id": "",
    "accepted_tree_hash": "",
    "paused": false,
    "pause_requested": false,
    "aborted": false,
    "abort_reason": "",
    "confirmations": newJArray(),
    "pending_confirmations": newJArray(),
    "human_gates": newJArray(),
    "pending_human_gates": newJArray(),
    "bootstrap": true,
    "steps": newJArray(),
    "plan_versions": newJArray(),
    "events": newJArray(),
    "cursor": 0,
    "cost": unknownUsage(),
    "usage_by_role": {"_total": unknownUsage()},
    "usage_by_task": newJObject(),
    "capabilities": {
      "commands": ["create_project", "ask_plan"],
      "revise_plan_pending": false,
      "recovery_exhausted": false,
      "worker_active": false
    },
    "workflow": {
      "objective": objective,
      "active_step": newJNull(),
      "obtained_proofs": newJArray(),
      "awaiting_verification": newJArray(),
      "next_decision": "ask",
      "blocked_reason": "",
      "engine_proposal": "Saisir une demande pour obtenir un aperçu local du plan.",
      "engine_verdict": {
        "last_verdict": "",
        "next_action": "ask",
        "proposal": "Saisir une demande pour obtenir un aperçu local du plan.",
        "output_incorrect": false,
        "incorrect_detail": ""
      }
    }
  }
  result["parcours"] = buildStudioParcours(result{"events"}, result{"steps"},
    result{"workflow"}, result{"capabilities"})

proc readProjectView*(store: RunStore; projectId: string; allowBootstrap = false;
                      objective = ""): JsonNode =
  ## One RunStore read snapshot, even while a worker commits. Never opens a writer,
  ## runs a schema migration, claims a lease or calls projectResume.
  if store.isNil or projectId.len == 0:
    if allowBootstrap: return bootstrapProjectView(projectId, objective)
    raise newException(ProjectMissing, "Existing store and project ID required")
  let snap = store.readProjectSnapshot(projectId, RecentEventLimit)
  if not snap.found:
    if allowBootstrap: return bootstrapProjectView(projectId, objective)
    raise newException(ProjectMissing, "Unknown project")
  let doc = parseJson(snap.stateJson)
  if doc.kind == JObject and doc.len == 0:
    if allowBootstrap:
      result = bootstrapProjectView(projectId, objective)
      result["cursor"] = %snap.eventSeq
      return
    raise newException(ProjectMissing, "Unknown project")
  if doc{"kind"}.getStr != "project_mission" or doc{"project_id"}.getStr != projectId:
    raise newException(ValueError, "Invalid project document")
  result = projectView(doc, snap.executionActive or snap.leaseStatus == "active")
  result["cursor"] = %snap.eventSeq
  ## Surface an active run lease without taking it.
  if snap.hasLease:
    result["run_lease"] = %*{
      "status": snap.leaseStatus,
      "owner": snap.leaseOwner,
      "attempt_id": snap.leaseAttemptId,
      "epoch": snap.leaseEpoch,
      "expires_at": snap.leaseExpiresAt
    }
  result["events"] = newJArray()
  for ev in snap.recentEvents:
    var item = newJObject()
    let nested = ev.payload{"payload"}
    for key in ["kind", "ts", "step_id", "plan_version", "verdict", "action",
                "message", "refuse_code", "command_id", "project_id", "epoch", "attempt_id"]:
      let top = ev.payload{key}
      if top != nil and top.kind != JNull:
        item[key] = top
      elif nested != nil and nested.kind == JObject:
        let subVal = nested{key}
        if subVal != nil and subVal.kind != JNull:
          item[key] = subVal
    if nested != nil and nested.kind == JObject:
      item["payload"] = nested
    item["seq"] = %ev.seq
    result["events"].add(item)
  var parcours = buildStudioParcours(result{"events"}, result{"steps"},
    result{"workflow"}, result{"capabilities"})
  let confs = result{"pending_confirmations"}
  if confs != nil and confs.kind == JArray and confs.len > 0:
    parcours{"patch","approval_required"} = %true
    parcours{"patch","patch_review_decision"} = %"approval_pending"
  let hGates = result{"pending_human_gates"}
  if hGates != nil and hGates.kind == JArray and hGates.len > 0:
    parcours{"patch","human_gate_required"} = %true
    parcours{"patch","human_gate_decision"} = %"pending"
  result["parcours"] = parcours

proc projectSummaryItem(pid: string; view: JsonNode): JsonNode =
  let caps = view{"capabilities"}
  %*{
    "project_id": pid,
    "objective": view{"objective"}.getStr,
    "last_verdict": view{"last_verdict"}.getStr,
    "next_action": view{"next_action"}.getStr,
    "current_plan_version": view{"current_plan_version"}.getInt,
    "paused": view{"paused"}.getBool,
    "aborted": view{"aborted"}.getBool,
    "worker_active": (if not caps.isNil: caps{"worker_active"}.getBool else: false),
    "bootstrap": view{"bootstrap"}.getBool,
    "cost": view{"cost"}
  }

proc listProjectSummaries*(store: RunStore; defaultProjectId: string = ""): JsonNode =
  ## List persisted projects in `store` (including bootstrapped `defaultProjectId` if absent).
  var items = newJArray()
  var seenDefault = false
  if not store.isNil:
    for pid in store.listProjectIds():
      if pid == defaultProjectId:
        seenDefault = true
      try:
        let snap = readProjectView(store, pid, allowBootstrap = false)
        items.add(projectSummaryItem(pid, snap))
      except CatchableError:
        discard
  if defaultProjectId.len > 0 and not seenDefault:
    items.add(projectSummaryItem(defaultProjectId, bootstrapProjectView(defaultProjectId)))
  %*{
    "schema": "nimfactory.studio-projects/v1",
    "default_project_id": defaultProjectId,
    "projects": items
  }
