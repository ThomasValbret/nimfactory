## Bridge: project/Studio human decisions feed nimgraph HumanInputPort (C9).
## Same injection pattern as lease_bridge / accounting_bridge (M7 lot 2).
## See docs/decisions/2026-12-01-m7-leases-ownership.md for the adapter style.

import std/[json, options, locks, tables, strutils]
import core/[ids, types]

export HumanInputPort, HumanInputResult, HumanConfirmResult

type
  HumanDecision* = object
    payload*: JsonNode
    approved*: bool
    reason*: string
    hasConfirm*: bool

  HumanDecisionStore* = ref object
    ## Process-local store of human gate inputs keyed by runId/nodeId.
    lock: Lock
    decisions: Table[string, HumanDecision]

proc humanDecisionKey*(runId: RunId; nodeId: NodeId): string =
  $runId & "/" & $nodeId

proc newHumanDecisionStore*(): HumanDecisionStore =
  result = HumanDecisionStore(decisions: initTable[string, HumanDecision]())
  initLock(result.lock)

proc submitHumanDecision*(
    store: HumanDecisionStore;
    runId: string;
    nodeId: string;
    payload: JsonNode;
    approved = true;
    reason = "";
    hasConfirm = true) =
  ## Record a human decision for later poll/confirm by HumanInputPort.
  doAssert not store.isNil
  let key = humanDecisionKey(RunId(runId.strip()), NodeId(nodeId.strip()))
  var pl =
    if payload.isNil: newJObject()
    else: payload.copy()
  acquire(store.lock)
  defer: release(store.lock)
  store.decisions[key] = HumanDecision(
    payload: pl,
    approved: approved,
    reason: reason,
    hasConfirm: hasConfirm
  )

proc clearHumanDecision*(
    store: HumanDecisionStore; runId: string; nodeId: string) =
  if store.isNil: return
  let key = humanDecisionKey(RunId(runId.strip()), NodeId(nodeId.strip()))
  acquire(store.lock)
  defer: release(store.lock)
  store.decisions.del(key)

proc peekHumanDecision*(
    store: HumanDecisionStore; runId: string; nodeId: string): Option[HumanDecision] =
  if store.isNil: return none(HumanDecision)
  let key = humanDecisionKey(RunId(runId.strip()), NodeId(nodeId.strip()))
  acquire(store.lock)
  defer: release(store.lock)
  if key in store.decisions:
    return some(store.decisions[key])
  none(HumanDecision)

proc humanPortFromStore*(store: HumanDecisionStore): HumanInputPort =
  ## Build a HumanInputPort that polls/confirm against the decision store (C9.2–C9.4).
  doAssert not store.isNil
  let st = store
  HumanInputPort(
    poll: proc(runId: RunId; nodeId: NodeId): HumanInputResult {.gcsafe.} =
      acquire(st.lock)
      defer: release(st.lock)
      let key = humanDecisionKey(runId, nodeId)
      if key in st.decisions:
        let d = st.decisions[key]
        return HumanInputResult(found: true, payload: d.payload.copy())
      HumanInputResult(found: false)
    ,
    confirm: proc(runId: RunId; nodeId: NodeId; payload: JsonNode): HumanConfirmResult {.gcsafe.} =
      discard payload
      acquire(st.lock)
      defer: release(st.lock)
      let key = humanDecisionKey(runId, nodeId)
      if key in st.decisions:
        let d = st.decisions[key]
        if d.hasConfirm:
          return HumanConfirmResult(approved: d.approved,
            reason: (if d.reason.len > 0: d.reason
                     elif d.approved: "approved by host"
                     else: "denied by host"))
      # Fail-closed when no explicit confirm was recorded (C9.4 / HostServices).
      HumanConfirmResult(approved: false, reason: "confirmation_unavailable")
  )

proc defaultGraphHumanStore*(): HumanDecisionStore =
  newHumanDecisionStore()

proc withGraphHumanPort*(
    baseStore: Option[HumanDecisionStore] = none(HumanDecisionStore);
    basePort: Option[HumanInputPort] = none(HumanInputPort)): tuple[
    store: Option[HumanDecisionStore], port: Option[HumanInputPort]] =
  ## Prefer an injected port; otherwise wrap an injected/default decision store.
  if basePort.isSome:
    return (baseStore, basePort)
  let store =
    if baseStore.isSome: baseStore
    else: some(defaultGraphHumanStore())
  (store, some(humanPortFromStore(store.get())))

proc approveStepPayload*(reason = "approved"): JsonNode =
  ## Canonical payload accepted by typical ncHuman outgoing contracts (approved: bool).
  %*{"approved": true, "reason": reason}

proc rejectStepPayload*(reason = "rejected"): JsonNode =
  %*{"approved": false, "reason": reason}

var gProjectHumanStore: HumanDecisionStore

proc sharedProjectHumanStore*(): HumanDecisionStore =
  ## Process-wide store shared by Studio/CLI approve_step|reject_step and DAG humanPort.
  if gProjectHumanStore.isNil:
    gProjectHumanStore = newHumanDecisionStore()
  gProjectHumanStore

proc resetSharedProjectHumanStore*() =
  ## Test helper: drop the process-wide store.
  gProjectHumanStore = nil

proc syncProjectHumanGate*(
    projectId, stepId: string;
    approved: bool;
    reason = "") =
  ## Adapter-side sync after approve_step / reject_step (kept out of pure project_command).
  let sid = stepId.strip()
  let pid = projectId.strip()
  if sid.len == 0 or pid.len == 0: return
  let rsn =
    if reason.strip().len > 0: reason.strip()
    elif approved: "approved"
    else: "rejected"
  let payload =
    if approved: approveStepPayload(rsn)
    else: rejectStepPayload(rsn)
  submitHumanDecision(
    sharedProjectHumanStore(),
    "project:" & pid,
    sid,
    payload,
    approved = approved,
    reason = rsn)

proc syncProjectHumanGateFromReport*(report: JsonNode) =
  ## Prefer receipt.human_gate fields when present.
  if report.isNil or report.kind != JObject: return
  let hg = report{"human_gate"}
  if hg.isNil or hg.kind != JObject: return
  syncProjectHumanGate(
    report{"project_id"}.getStr,
    hg{"step_id"}.getStr,
    hg{"approved"}.getBool(false),
    hg{"reason"}.getStr(""))
