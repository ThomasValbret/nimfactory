## Normative v0.2 contracts tests: strict JSON validation, schemas, P1 VerdictLedger,
## CommandEnvelope, pure ContractEnvelope, and MemoryRunStore v0.2 port behavior.

import std/[os, json, strutils, tables]
import nimfactory/contracts

proc fixtureDir(): string =
  if dirExists("tests/fixtures/contracts"):
    return "tests/fixtures/contracts"
  if dirExists(getAppDir() / ".." / "fixtures" / "contracts"):
    return getAppDir() / ".." / "fixtures" / "contracts"
  "tests/fixtures/contracts"

proc readFixture(name: string): string =
  readFile(fixtureDir() / name)

template expectFactoryErr(expectedCode: FactoryErrorCode; body: untyped) =
  var raised = false
  try:
    body
  except FactoryError as e:
    raised = true
    doAssert e.code == expectedCode, "expected " & $expectedCode & " got " & $e.code & ": " & e.msg
  doAssert raised, "expected FactoryError(" & $expectedCode & ")"

block v02IdsAndErrors:
  doAssert $checkId("chk-1") == "chk-1"
  doAssert checkId("chk-1") == checkId("chk-1")
  doAssert $treeId("tree-1") == "tree-1"
  doAssert $missionId("m-1") == "m-1"
  doAssert $stepId("s-1") == "s-1"
  doAssert $attemptId("a-1") == "a-1"
  doAssert $reservationId("r-1") == "r-1"
  doAssert $commandId("c-1") == "c-1"
  doAssert $roleId("impl") == "impl"
  doAssert $mandateRef("man-1") == "man-1"
  doAssert $toolRef("tool-1") == "tool-1"
  doAssert $recipeRef("rec-1") == "rec-1"
  doAssert $snapshotRef("snap-1") == "snap-1"
  doAssert $fragmentId("frag-1") == "frag-1"
  doAssert $requirementId("req-1") == "req-1"
  doAssert $seedId("seed-1") == "seed-1"
  doAssert $taskId("task-1") == "task-1"
  doAssert $revisionId("rev-1") == "rev-1"
  doAssert $fecCheckFailed == "check_failed"
  doAssert $fecLeaseConflict == "lease_conflict"
  doAssert $fecPlanVersionConflict == "plan_version_conflict"
  doAssert $fecOracleBoundaryViolation == "oracle_boundary_violation"
  doAssert $fecSafetyGateDenied == "safety_gate_denied"

block validateHelpers:
  let obj = parseJsonStrict("""{"s":"ok","blank":"  ","n":5,"b":true,"xs":["a","b"],"schema":"nimfactory.check-spec/0.2"}""")
  doAssert requireNonEmptyString(obj, "s") == "ok"
  expectFactoryErr(fecValidationFailed):
    discard requireNonEmptyString(obj, "blank")
  doAssert requireIntField(obj, "n", minVal = 0, maxVal = 10) == 5
  expectFactoryErr(fecValidationFailed):
    discard requireIntField(obj, "n", minVal = 6)
  doAssert requireBoolField(obj, "b") == true
  doAssert requireStringSeqField(obj, "xs") == @["a", "b"]
  acceptSchemaMajor(obj["schema"].getStr, "nimfactory.check-spec", "0")
  expectFactoryErr(fecSchemaMismatch):
    acceptSchemaMajor(obj["schema"].getStr, "nimfactory.check-spec", "1")

block positiveFixturesRoundtrip:
  let spec = checkSpecFromJsonStrict(readFixture("check_spec_ok.json"))
  doAssert $spec.checkId == "chk-unit-tests"
  doAssert spec.kind == ckCommand
  doAssert spec.mandatory
  let specBack = checkSpecFromJsonStrict($checkSpecToJson(spec))
  doAssert specBack == spec

  let res = checkResultFromJsonStrict(readFixture("check_result_ok.json"))
  doAssert res.status == csExecuted
  doAssert res.outcome == coPass
  let resBack = checkResultFromJsonStrict($checkResultToJson(res))
  doAssert resBack == res

  let ledger = verdictLedgerFromJsonStrict(readFixture("verdict_ledger_ok.json"))
  doAssert ledger.verdict == vdDone
  doAssert evaluateDone(ledger).ok
  let ledgerBack = verdictLedgerFromJsonStrict($verdictLedgerToJson(ledger))
  doAssert ledgerBack.verdict == vdDone

  let env = commandEnvelopeFromJsonStrict(readFixture("command_envelope_ok.json"))
  doAssert env.commandId == "cmd-revise-001"
  doAssert env.kind == "revise_plan"
  doAssert env.hasExpectedPlanVersion and env.expectedPlanVersion == 1
  let envBack = commandEnvelopeFromJsonStrict($commandEnvelopeToJson(env))
  doAssert envBack.commandId == env.commandId
  doAssert envBack.expectedPlanVersion == 1

block pureContractEnvelope:
  var ce = ContractEnvelope(
    factory: defaultMeta(),
    message: %*{"role": "User", "content": "bonjour"},
    payload: resultToJson(defaultResult(rsOk))
  )
  ce.factory.messageId = "m-pure-1"
  ce.factory.runId = "r-pure-1"
  ce.factory.activationId = "a-pure-1"
  ce.factory.attemptId = "t-pure-1"
  ce.factory.correlationId = "c-pure-1"
  ce.factory.payloadSchema = ResultSchema
  let ceBack = contractEnvelopeFromJsonStrict(contractNdjsonLine(ce))
  doAssert ceBack.factory.messageId == "m-pure-1"
  doAssert ceBack.message["content"].getStr == "bonjour"
  expectFactoryErr(fecValidationFailed):
    discard contractEnvelopeFromJsonStrict("""{
      "factory": {
        "schema":"nimfactory.meta/0.1","message_id":"m","run_id":"r",
        "activation_id":"a","attempt_id":"t","epoch":0,
        "correlation_id":"c","causation_id":null,
        "payload_schema":"nimfactory.result/0.1","extensions":{}
      },
      "message": {"role": "UnknownRole", "content": "x"}
    }""")

block negativeStrictValidation:
  # Unknown top-level field
  expectFactoryErr(fecValidationFailed):
    discard checkSpecFromJsonStrict(readFixture("check_spec_bad_unknown.json"))

  # Unknown nested field inside expect
  expectFactoryErr(fecValidationFailed):
    discard checkSpecFromJsonStrict("""{
      "schema": "nimfactory.check-spec/0.2",
      "check_id": "chk-nested",
      "kind": "command",
      "cmd": ["echo", "ok"],
      "expect": {"has_exit_code": true, "exit_code": 0, "bogus": 1},
      "mandatory": true,
      "timeout_ms": 1000
    }""")

  # not_executed + outcome=pass forbidden
  expectFactoryErr(fecValidationFailed):
    discard checkResultFromJsonStrict(readFixture("check_result_not_exec_pass.json"))

  # csExecuted without tree_ref or observation forbidden
  expectFactoryErr(fecMissingRequiredInput):
    discard checkResultFromJsonStrict("""{
      "schema": "nimfactory.check-result/0.2",
      "check_id": "chk-1",
      "kind": "command",
      "status": "executed",
      "outcome": "pass",
      "tree_ref": "",
      "observation": "art-1",
      "exit_code": 0,
      "ran_at": 100
    }""")
  expectFactoryErr(fecMissingRequiredInput):
    discard checkResultFromJsonStrict("""{
      "schema": "nimfactory.check-result/0.2",
      "check_id": "chk-1",
      "kind": "command",
      "status": "executed",
      "outcome": "pass",
      "tree_ref": "tree-1",
      "observation": "",
      "exit_code": 0,
      "ran_at": 100
    }""")

  # vdDone without checks/final_tree forbidden (Witness T3 contract guard)
  expectFactoryErr(fecCheckFailed):
    discard verdictLedgerFromJsonStrict(readFixture("verdict_ledger_done_without_checks.json"))

  # vdDone with deferred check on final_tree forbidden
  expectFactoryErr(fecCheckFailed):
    discard verdictLedgerFromJsonStrict("""{
      "schema": "nimfactory.verdict-ledger/0.2",
      "mission_id": "m-1",
      "plan_version": 1,
      "final_tree": "tree-1",
      "mandatory_check_ids": ["chk-1"],
      "results": [
        {
          "schema": "nimfactory.check-result/0.2",
          "check_id": "chk-1",
          "kind": "command",
          "status": "executed",
          "outcome": "pass",
          "tree_ref": "tree-1",
          "observation": "art-1",
          "exit_code": 0,
          "ran_at": 100
        },
        {
          "schema": "nimfactory.check-result/0.2",
          "check_id": "chk-extra",
          "kind": "oracle",
          "status": "deferred",
          "outcome": "fail",
          "tree_ref": "tree-1",
          "observation": "",
          "exit_code": 0,
          "ran_at": 100
        }
      ],
      "verdict": "done",
      "recorded_at": 101
    }""")

  # vdDone with pass on wrong tree_ref forbidden
  expectFactoryErr(fecCheckFailed):
    discard verdictLedgerFromJsonStrict("""{
      "schema": "nimfactory.verdict-ledger/0.2",
      "mission_id": "m-1",
      "plan_version": 1,
      "final_tree": "tree-final",
      "mandatory_check_ids": ["chk-1"],
      "results": [
        {
          "schema": "nimfactory.check-result/0.2",
          "check_id": "chk-1",
          "kind": "command",
          "status": "executed",
          "outcome": "pass",
          "tree_ref": "tree-stale",
          "observation": "art-1",
          "exit_code": 0,
          "ran_at": 100
        }
      ],
      "verdict": "done",
      "recorded_at": 101
    }""")

  # Duplicate keys (including unicode escape collision)
  expectFactoryErr(fecDuplicateKey):
    discard parseJsonStrict("""{"check_id": "a", "\u0063heck_id": "b"}""")

  # NaN / Inf / 1e999
  expectFactoryErr(fecInvalidJson):
    discard parseJsonStrict("""{"x": NaN}""")
  expectFactoryErr(fecInvalidJson):
    discard parseJsonStrict("""{"x": Infinity}""")
  expectFactoryErr(fecNonFiniteNumber):
    discard parseJsonStrict("""{"x": 1e999}""")

  # CommandEnvelope invalid cases
  expectFactoryErr(fecValidationFailed):
    discard commandEnvelopeFromJsonStrict("""{
      "schema": "nimfactory.command-envelope/0.2",
      "command_id": "cmd-1",
      "kind": "run",
      "project_id": "p-1",
      "unknown": 1
    }""")
  expectFactoryErr(fecValidationFailed):
    discard commandEnvelopeFromJsonStrict("""{
      "schema": "nimfactory.command-envelope/0.2",
      "command_id": "",
      "kind": "run",
      "project_id": "p-1"
    }""")
  expectFactoryErr(fecValidationFailed):
    discard commandEnvelopeFromJsonStrict("""{
      "schema": "nimfactory.command-envelope/0.2",
      "command_id": "cmd-1",
      "kind": "run",
      "project_id": "p-1",
      "expected_plan_version": -1
    }""")

block memoryRunStoreV02:
  let ms = newMemoryRunStore()
  let key = ActivationKey(missionId: "m-1", planVersion: 1, stepId: "s-1", branch: "main")
  let a1 = ms.acquire(key, 30_000, "worker-1")
  doAssert a1.kind == aqAcquired
  doAssert a1.lease.epoch == 1
  let a2 = ms.acquire(key, 30_000, "worker-2")
  doAssert a2.kind == aqBusy
  doAssert ms.heartbeat(key, a1.lease, 30_000)
  ms.release(key, a1.lease, aoSucceeded)
  let a3 = ms.acquire(key, 30_000, "worker-2")
  doAssert a3.kind == aqAcquired
  doAssert a3.lease.epoch == 2

  let dFail = ms.tryMarkDone("m-1", "tree-1", @["chk-1"])
  doAssert not dFail.ok
  let cr = checkResultFromJsonStrict(readFixture("check_result_ok.json"))
  ms.recordVerdict("m-1", cr)
  let dOk = ms.tryMarkDone("m-1", "tree-sha256-abcdef0123456789", @["chk-unit-tests"])
  doAssert dOk.ok

  # M1b parity: missingChecks/deferredChecks/failedChecks, run.done event, upsert,
  # finishCommand metadata, and commitTransition/putRunState done gate.
  doAssert "chk-1" in dFail.missingChecks
  let recDone = ms.recover("m-1")
  var sawRunDone = false
  for ev in recDone["events"]:
    if ev{"kind"}.getStr == "run.done" and ev{"final_tree"}.getStr == "tree-sha256-abcdef0123456789":
      sawRunDone = true
  doAssert sawRunDone, "MemoryRunStore.tryMarkDone must emit run.done event"

  # Upsert (fail then pass on same checkId + treeRef)
  var crFail = cr
  crFail.checkId = checkId("chk-upsert")
  crFail.treeRef = treeId("tree-upsert")
  crFail.outcome = coFail
  ms.recordVerdict("m-upsert", crFail)
  let dUpsertFail = ms.tryMarkDone("m-upsert", "tree-upsert", @["chk-upsert"])
  doAssert not dUpsertFail.ok
  doAssert "chk-upsert" in dUpsertFail.failedChecks
  doAssert "chk-upsert" in dUpsertFail.missingChecks
  var crPass = crFail
  crPass.outcome = coPass
  ms.recordVerdict("m-upsert", crPass)
  let dUpsertOk = ms.tryMarkDone("m-upsert", "tree-upsert", @["chk-upsert"])
  doAssert dUpsertOk.ok

  # commitTransition & putRunState done gates on MemoryRunStore
  expectFactoryErr(fecCheckFailed):
    discard ms.commitTransition("m-unverified", %*{
      "transition_id": "tx-done-bad",
      "epoch": 1,
      "state": {"status": "done", "verdict": "done", "accepted_tree_ref": "", "checks": []}
    })
  expectFactoryErr(fecCheckFailed):
    ms.putRunState("m-unverified", %*{"verdict": "done", "status": "done"})

  # finishCommand metadata parity
  let cmdEnv = CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-mem-1",
    kind: "run",
    projectId: "p-mem",
    payload: newJObject()
  )
  discard ms.beginCommand(cmdEnv)
  ms.finishCommand(cmdEnv, %*{"ok": true})
  let loadedCmd = ms.loadCommand("p-mem", "cmd-mem-1")
  doAssert loadedCmd.phase == cpDone
  doAssert loadedCmd.body{"schema"}.getStr == CommandEnvelopeSchema
  doAssert loadedCmd.body{"finished_ts"}.getStr.len > 0

block memoryRunStoreM2aParity:
  let ms = newMemoryRunStore()
  # activationKeyString collision freedom on ':'
  let kColon1 = ActivationKey(missionId: "project:a", planVersion: 1, stepId: "b", branch: "main")
  let kColon2 = ActivationKey(missionId: "project", planVersion: 1, stepId: "a:b", branch: "main")
  doAssert activationKeyString(kColon1) != activationKeyString(kColon2)

  # peekLease missing -> active -> expired -> recovered -> released
  let lk = ActivationKey(missionId: "project:mem-m2a", planVersion: 1, stepId: "step-1", branch: "main")
  doAssert not ms.peekLease(lk).found

  let acq1 = ms.acquire(lk, 40, "w1")
  doAssert acq1.kind == aqAcquired
  doAssert acq1.lease.epoch == 1
  let pActive = ms.peekLease(lk)
  doAssert pActive.found and pActive.active and not pActive.expired
  doAssert pActive.lease.owner == "w1"

  # commitProjectState happy path + expectedPlanVersion check + done gate
  ms.commitProjectState("project:mem-m2a", lk, acq1.lease,
    %*{"kind": "project_mission", "project_id": "mem-m2a", "current_plan_version": 1},
    expectedPlanVersion = 0,
    eventKind = "project.ask",
    eventPayload = %*{"plan_version": 1})

  expectFactoryErr(fecPlanVersionConflict):
    ms.commitProjectState("project:mem-m2a", lk, acq1.lease,
      %*{"kind": "project_mission", "project_id": "mem-m2a", "current_plan_version": 2},
      expectedPlanVersion = 0)

  expectFactoryErr(fecCheckFailed):
    ms.commitProjectState("project:mem-m2a", lk, acq1.lease,
      %*{"kind": "project_mission", "project_id": "mem-m2a", "verdict": "done", "final_tree": "", "mandatory_check_ids": ["chk-1"]},
      expectedPlanVersion = 1)

  # Expire TTL -> heartbeat returns false; peekLease shows expired; commitProjectState logs lease.stale_rejected
  sleep(70)
  let pExp = ms.peekLease(lk)
  doAssert pExp.found and not pExp.active and pExp.expired
  doAssert not ms.heartbeat(lk, acq1.lease, 500)

  expectFactoryErr(fecLeaseConflict):
    ms.commitProjectState("project:mem-m2a", lk, acq1.lease,
      %*{"kind": "project_mission", "project_id": "mem-m2a", "current_plan_version": 9},
      expectedPlanVersion = 1)

  # Recover into epoch 2 -> stale epoch 1 release is rejected without clobbering epoch 2
  let acq2 = ms.acquire(lk, 5000, "w2")
  doAssert acq2.kind == aqRecovered
  doAssert acq2.lease.epoch == 2
  ms.release(lk, acq1.lease, aoFailed)
  let pAfterStaleRel = ms.peekLease(lk)
  doAssert pAfterStaleRel.active and pAfterStaleRel.lease.epoch == 2
  doAssert pAfterStaleRel.outcome == ""

  # Idempotent release on epoch 2 (second release must not overwrite aoSucceeded)
  ms.release(lk, acq2.lease, aoSucceeded)
  ms.release(lk, acq2.lease, aoFailed)
  let pReleased = ms.peekLease(lk)
  doAssert pReleased.found and not pReleased.active and not pReleased.expired
  doAssert pReleased.outcome == "succeeded"

  # readEvents pagination + audit events
  let allEvs = ms.readEvents("project:mem-m2a", afterSeq = 0, limit = 100)
  var sawAcquired, sawRecovered, sawReleased, sawStale = false
  for ev in allEvs:
    case ev{"kind"}.getStr
    of "lease.acquired": sawAcquired = true
    of "lease.recovered": sawRecovered = true
    of "lease.released": sawReleased = true
    of "lease.stale_rejected": sawStale = true
    else: discard
  doAssert sawAcquired and sawRecovered and sawReleased and sawStale
  if allEvs.len >= 3:
    let page = ms.readEvents("project:mem-m2a", afterSeq = 1, limit = 2)
    doAssert page.len == 2
    doAssert page[0]{"seq"}.getInt == 2
    doAssert page[1]{"seq"}.getInt == 3

  # TTL-backed claimProjectRunLease / peekProjectRunLease / readProjectSnapshot
  let c1 = ms.claimProjectRunLease("mem-m2a", 101, "s")
  doAssert c1.ok and not c1.alreadyHeld
  let c2 = ms.claimProjectRunLease("mem-m2a", 102, "s")
  doAssert not c2.ok and c2.alreadyHeld
  let pk = ms.peekProjectRunLease("mem-m2a")
  doAssert pk.active and pk.owner == "pid:101"
  let snap = ms.readProjectSnapshot("mem-m2a", 10)
  doAssert snap.found and snap.hasLease and snap.leaseStatus == "active"
  doAssert snap.leaseOwner == "pid:101" and snap.leaseEpoch == 1
  ms.releaseProjectRunLease("mem-m2a", 101, "s")
  doAssert not ms.peekProjectRunLease("mem-m2a").active

block duplicateCheckIdAndWhitespaceHardening:
  let passRes = checkResultFromJsonStrict(readFixture("check_result_ok.json"))
  var failRes = passRes
  failRes.outcome = coFail
  let ledgerFailThenPass = VerdictLedger(
    schema: VerdictLedgerSchema,
    missionId: missionId("m-dup"),
    planVersion: 1,
    finalTree: treeId("tree-sha256-abcdef0123456789"),
    mandatoryCheckIds: @[checkId("chk-unit-tests")],
    results: @[failRes, passRes],
    verdict: vdDone,
    recordedAt: 100
  )
  let ledgerPassThenFail = VerdictLedger(
    schema: VerdictLedgerSchema,
    missionId: missionId("m-dup"),
    planVersion: 1,
    finalTree: treeId("tree-sha256-abcdef0123456789"),
    mandatoryCheckIds: @[checkId("chk-unit-tests")],
    results: @[passRes, failRes],
    verdict: vdDone,
    recordedAt: 100
  )
  doAssert not evaluateDone(ledgerFailThenPass).ok
  doAssert not evaluateDone(ledgerPassThenFail).ok

  # Whitespace-padded tree_ref / check_id / final_tree rejected
  var wsResult = passRes
  wsResult.treeRef = treeId(" tree-sha256-abcdef0123456789 ")
  expectFactoryErr(fecValidationFailed):
    validateCheckResult(wsResult)
  var wsCid = passRes
  wsCid.checkId = checkId(" chk-unit-tests ")
  expectFactoryErr(fecValidationFailed):
    validateCheckResult(wsCid)
  let wsLedger = VerdictLedger(
    schema: VerdictLedgerSchema,
    missionId: missionId("m-ws"),
    planVersion: 1,
    finalTree: treeId(" tree-sha256-abcdef0123456789 "),
    mandatoryCheckIds: @[checkId("chk-unit-tests")],
    results: @[passRes],
    verdict: vdDone,
    recordedAt: 100
  )
  doAssert not evaluateDone(wsLedger).ok

  # Direct JsonNode NaN / Inf rejection & whitespace meta IDs
  expectFactoryErr(fecNonFiniteNumber):
    discard resultFromJson(%*{
      "schema": ResultSchema,
      "status": "ok",
      "outputs": {"bad": newJFloat(NaN)},
      "needs": [],
      "diagnostics": []
    })
  expectFactoryErr(fecNonFiniteNumber):
    discard metaFromJson(%*{
      "schema": MetaSchema,
      "message_id": "m-1",
      "run_id": "r-1",
      "activation_id": "a-1",
      "attempt_id": "t-1",
      "epoch": 1,
      "correlation_id": "c-1",
      "causation_id": newJNull(),
      "payload_schema": ResultSchema,
      "extensions": {"bad": newJFloat(Inf)}
    })
  expectFactoryErr(fecMissingRequiredInput):
    discard metaFromJson(%*{
      "schema": MetaSchema,
      "message_id": "   ",
      "run_id": "r-1",
      "activation_id": "a-1",
      "attempt_id": "t-1",
      "epoch": 1,
      "correlation_id": "c-1",
      "causation_id": newJNull(),
      "payload_schema": ResultSchema,
      "extensions": {}
    })

  # Bug 6 regression: whitespace-padded IDs in validateMeta & commandEnvelopeFromJsonStrict
  for fieldName in ["message_id", "run_id", "activation_id", "attempt_id", "correlation_id"]:
    var metaNode = %*{
      "schema": MetaSchema,
      "message_id": "m-1",
      "run_id": "r-1",
      "activation_id": "a-1",
      "attempt_id": "t-1",
      "epoch": 1,
      "correlation_id": "c-1",
      "causation_id": newJNull(),
      "payload_schema": ResultSchema,
      "extensions": {}
    }
    metaNode[fieldName] = %(" padded-" & fieldName & " ")
    expectFactoryErr(fecValidationFailed):
      discard metaFromJson(metaNode)

  for badEnv in [
    """{"schema":"nimfactory.command-envelope/0.2","command_id":" cmd-1 ","kind":"run","project_id":"p-1"}""",
    """{"schema":"nimfactory.command-envelope/0.2","command_id":"cmd-1","kind":" run ","project_id":"p-1"}""",
    """{"schema":"nimfactory.command-envelope/0.2","command_id":"cmd-1","kind":"run","project_id":" p-1 "}"""
  ]:
    expectFactoryErr(fecValidationFailed):
      discard commandEnvelopeFromJsonStrict(badEnv)

  # M1b R3 polish: whitespace-padded/only tree_ref and observation rejected across all CheckStatus values,
  # while empty "" remains accepted for non-executed statuses.
  for st in ["failed", "deferred", "not_executed"]:
    let emptyOk = checkResultFromJsonStrict("""{
      "schema": "nimfactory.check-result/0.2",
      "check_id": "chk-1",
      "kind": "command",
      "status": """" & st & """",
      "outcome": "fail",
      "tree_ref": "",
      "observation": "",
      "exit_code": 1,
      "ran_at": 100
    }""")
    doAssert $emptyOk.treeRef == ""
    doAssert $emptyOk.observation == ""

    expectFactoryErr(fecValidationFailed):
      discard checkResultFromJsonStrict("""{
        "schema": "nimfactory.check-result/0.2",
        "check_id": "chk-1",
        "kind": "command",
        "status": """" & st & """",
        "outcome": "fail",
        "tree_ref": " ",
        "observation": "",
        "exit_code": 1,
        "ran_at": 100
      }""")

    expectFactoryErr(fecValidationFailed):
      discard checkResultFromJsonStrict("""{
        "schema": "nimfactory.check-result/0.2",
        "check_id": "chk-1",
        "kind": "command",
        "status": """" & st & """",
        "outcome": "fail",
        "tree_ref": "",
        "observation": " art-1 ",
        "exit_code": 1,
        "ran_at": 100
      }""")

block m2bEventSchemaCanonicalAndMemoryParity:
  # RunEvent positive & negative fixtures
  let evOk = runEventFromJsonStrict(readFixture("event_ok.json"))
  doAssert evOk.schema == EventSchema
  doAssert evOk.seq == 1
  doAssert evOk.runId == "project:demo"
  doAssert evOk.kind == "command.completed"
  doAssert evOk.ts == "2026-11-28T20:00:00Z"
  doAssert evOk.projectId == "demo"
  doAssert evOk.commandId == "cmd-001"
  doAssert evOk.hasPlanVersion and evOk.planVersion == 1
  doAssert evOk.hasEpoch and evOk.epoch == 1
  doAssert evOk.attemptId == "att-1"
  let evBack = runEventFromJsonStrict($runEventToJson(evOk))
  doAssert evBack.seq == evOk.seq and evBack.kind == evOk.kind

  expectFactoryErr(fecValidationFailed):
    discard runEventFromJsonStrict(readFixture("event_bad_unknown.json"))
  expectFactoryErr(fecValidationFailed):
    discard runEventFromJsonStrict("""{
      "schema": "nimfactory.event/0.2",
      "seq": 1,
      "run_id": "r-1",
      "kind": "k",
      "ts": "not-an-iso-ts"
    }""")

  # CommandEnvelope bad kind fixture rejected; all valid kinds accepted
  expectFactoryErr(fecValidationFailed):
    discard commandEnvelopeFromJsonStrict(readFixture("command_envelope_bad_kind.json"))
  for k in ValidCommandKinds:
    let e = commandEnvelopeFromJson(%*{
      "schema": CommandEnvelopeSchema,
      "command_id": "cmd-" & k,
      "kind": k,
      "project_id": "p-kinds",
      "payload": {}
    })
    doAssert e.kind == k

  # Canonical fingerprint key-order invariance vs payload sensitivity
  let envA = CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-fp",
    kind: "create_project",
    projectId: "p-fp",
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: parseJsonStrict("""{"b":2,"a":{"y":2,"x":1}}""")
  )
  let envB = CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-fp",
    kind: "create_project",
    projectId: "p-fp",
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: parseJsonStrict("""{"a":{"x":1,"y":2},"b":2}""")
  )
  let envC = CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-fp",
    kind: "create_project",
    projectId: "p-fp",
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: false,
    payload: envA.payload
  )
  doAssert commandRequestFingerprint(envA) == commandRequestFingerprint(envB)
  doAssert commandRequestFingerprint(envA) != commandRequestFingerprint(envC)

  # MemoryRunStore M2b parity: beginCommand conflict, finishCommand preservation + events,
  # run-scoped appendEvent dedup & epoch fencing, strict readEvents
  let ms = newMemoryRunStore()
  let c1 = CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-m2b-1",
    kind: "ask_plan",
    projectId: "p-m2b",
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: %*{"objective": "Build CLI", "cwd": "/tmp"}
  )
  let r1 = ms.beginCommand(c1)
  doAssert r1.phase == cpFresh
  ms.finishCommand(c1, %*{"ok": true, "verdict": "plan_ready", "current_plan_version": 1})
  let rReplay = ms.beginCommand(c1)
  doAssert rReplay.phase == cpDone
  doAssert rReplay.body{"command"}.getStr == "ask_plan"
  doAssert rReplay.body{"request_hash"}.getStr == commandRequestFingerprint(c1)
  doAssert rReplay.body{"expected_plan_version"}.getInt == 0

  var cConflict = c1
  cConflict.payload = %*{"objective": "Different objective", "cwd": "/tmp"}
  expectFactoryErr(fecValidationFailed):
    discard ms.beginCommand(cConflict)

  # run-scoped message_id dedup + epoch fencing
  ms.appendEvent("run-alpha", %*{"kind": "msg.in", "message_id": "mid-shared", "epoch": 1})
  ms.appendEvent("run-beta", %*{"kind": "msg.in", "message_id": "mid-shared", "epoch": 1})
  doAssert ms.readEvents("run-alpha", 0, 10).len == 1
  doAssert ms.readEvents("run-beta", 0, 10).len == 1
  discard ms.claimLease("run-alpha", "owner-2") # epoch -> 2
  expectFactoryErr(fecStaleSnapshot):
    ms.appendEvent("run-alpha", %*{"kind": "msg.late", "message_id": "mid-late", "epoch": 1})

  for ev in ms.readEvents("project:p-m2b", 0, 50):
    discard runEventFromJson(ev)
  let cmdEvs = ms.readEvents("project:p-m2b", 0, 50)
  doAssert cmdEvs.len == 1 and cmdEvs[0]{"kind"}.getStr == "command.completed"

block m1ContractsV02AndPricing:
  # ProjectRecipe roundtrip + all E2E tier3_4 recipes
  let rec = projectRecipeFromJsonStrict(readFixture("recipe_ok.json"))
  doAssert $rec.recipeId == "stack.nim.cli"
  doAssert rec.detect.language == "nim"
  doAssert rec.checks.len == 1
  doAssert projectRecipeFromJsonStrict($projectRecipeToJson(rec)) == rec

  let tier34Recipes = "tests/e2e/fixtures/tier3_4/recipes"
  if dirExists(tier34Recipes):
    var count = 0
    for kind, path in walkDir(tier34Recipes):
      if kind == pcFile and path.endsWith(".json"):
        let parsed = projectRecipeFromJsonStrict(readFile(path))
        doAssert parsed.schema == RecipeSchema
        doAssert parsed.detect.language.len > 0
        inc count
    doAssert count >= 5, "expected at least 5 tier3_4 recipes"

  expectFactoryErr(fecValidationFailed):
    discard projectRecipeFromJsonStrict(readFixture("recipe_bad_unknown.json"))

  # ChangeSetProposal roundtrip + negative + normalization
  let cs = changeSetProposalFromJsonStrict(readFixture("changeset_ok.json"))
  doAssert $cs.stepId == "step-impl-1"
  doAssert cs.ops.len == 2 and cs.ops[0].kind == foCreate and cs.ops[1].kind == foPatch
  doAssert changeSetProposalFromJsonStrict($changeSetProposalToJson(cs)) == cs

  expectFactoryErr(fecValidationFailed):
    discard changeSetProposalFromJsonStrict(readFixture("changeset_bad_empty_ops.json"))
  expectFactoryErr(fecValidationFailed):
    discard changeSetProposalFromJsonStrict("""{
      "schema": "nimfactory.changeset/0.2",
      "step_id": "s-1",
      "ops": [{"kind": "create", "path": "../escape.py", "content": "x"}]
    }""")
  expectFactoryErr(fecValidationFailed):
    discard changeSetProposalFromJsonStrict("""{
      "schema": "nimfactory.changeset/0.2",
      "step_id": "s-1",
      "ops": [{"kind": "replace", "path": "/etc/passwd", "content": "x"}]
    }""")

  # normalizeChangeSetProposal: changes, edits, patched_content
  let normChanges = normalizeChangeSetProposal(%*{
    "target_file": "src/main.py",
    "decision": "multi",
    "changes": [
      {"path": "src/main.py", "content": "print(1)\n"},
      {"path": "tests/test_main.py", "content": "assert True\n"}
    ]
  }, defaultStepId = "s-norm")
  doAssert normChanges.ops.len == 2
  doAssert normChanges.ops[0].path == "src/main.py"
  doAssert normChanges.ops[1].path == "tests/test_main.py"

  let normEdits = normalizeChangeSetProposal(%*{
    "target_file": "src/app.nim",
    "decision": "patch_it",
    "edits": [
      {"oldText": "echo 1", "newText": "echo 2"},
      {"insertLineAfter": "proc main() =", "newText": "  echo 3"}
    ]
  }, defaultStepId = "s-edits")
  doAssert normEdits.ops.len == 2
  doAssert normEdits.ops[0].kind == foPatch and normEdits.ops[0].search == "echo 1"
  doAssert normEdits.ops[1].anchorOp == "insert_line_after"

  let pyMockPath = "tests/e2e/fixtures/tier3_4/mock_llm/py_app_sequence.json"
  if fileExists(pyMockPath):
    let pyMock = parseJson(readFile(pyMockPath))
    let roleMap = pyMock["role_map"]
    # Prefer M11 §3.2 implement anchor; keep legacy keys for older fixtures.
    let implNode =
      if roleMap.hasKey("Réalise cette étape dans le mandat|implementer"):
        roleMap["Réalise cette étape dans le mandat|implementer"]
      elif roleMap.hasKey("Réalise cette étape dans le mandat"):
        roleMap["Réalise cette étape dans le mandat"]
      elif roleMap.hasKey("réalisation|implementer"):
        roleMap["réalisation|implementer"]
      elif roleMap.hasKey("réalisation"):
        roleMap["réalisation"]
      else:
        roleMap["implementer"]
    let implContent = implNode["content"]
    let normPy = normalizeChangeSetProposal(implContent, "impl_py_cli")
    doAssert normPy.ops.len == 2

  # TaskIntent roundtrip + negative
  let ti = taskIntentFromJsonStrict(readFixture("task_intent_ok.json"))
  doAssert $ti.taskId == "task-001"
  doAssert ti.requirements.len == 1 and ti.expectedOutputs.len == 1
  doAssert taskIntentFromJsonStrict($taskIntentToJson(ti)) == ti
  expectFactoryErr(fecValidationFailed):
    discard taskIntentFromJsonStrict(readFixture("task_intent_bad_unknown.json"))

  # ObjectiveContract (nimfactory.objective/0.1) roundtrip + negatives
  let oc = objectiveContractFromJsonStrict(readFixture("objective_contract_ok.json"))
  doAssert oc.schema == ObjectiveContractSchema
  doAssert oc.goal.startsWith("Deliver a Python CLI")
  doAssert oc.checks.len == 3
  doAssert "file_exists:hello.py" in oc.checks
  doAssert oc.expectedFiles == @["hello.py"]
  doAssert "vendor" in oc.excludedPaths
  doAssert oc.toolchain == "python"
  doAssert objectiveContractFromJsonStrict($objectiveContractToJson(oc)) == oc
  expectFactoryErr(fecValidationFailed):
    discard objectiveContractFromJsonStrict(readFixture("objective_contract_bad_unknown.json"))
  expectFactoryErr(fecValidationFailed):
    discard objectiveContractFromJsonStrict(readFixture("objective_contract_bad_empty_checks.json"))
  expectFactoryErr(fecSchemaMismatch):
    discard objectiveContractFromJsonStrict("""{
      "schema": "nimfactory.objective/0.2",
      "goal": "x",
      "checks": ["program_runs"],
      "expected_files": [],
      "excluded_paths": [],
      "toolchain": "generic"
    }""")
  expectFactoryErr(fecValidationFailed):
    discard objectiveContractFromJsonStrict("""{
      "schema": "nimfactory.objective/0.1",
      "goal": "x",
      "checks": [" program_runs"],
      "expected_files": [],
      "excluded_paths": [],
      "toolchain": "generic"
    }""")
  expectFactoryErr(fecValidationFailed):
    discard objectiveContractFromJsonStrict("""{
      "schema": "nimfactory.objective/0.1",
      "goal": "x",
      "checks": ["program_runs"],
      "expected_files": ["../secret"],
      "excluded_paths": [],
      "toolchain": "generic"
    }""")

  # RevisionProposal + ReflectionPolicy roundtrip + negative
  let rp = revisionProposalFromJsonStrict(readFixture("revision_proposal_ok.json"))
  doAssert $rp.revisionId == "rev-001"
  doAssert rp.planDelta.added.len == 1
  doAssert revisionProposalFromJsonStrict($revisionProposalToJson(rp)) == rp
  expectFactoryErr(fecValidationFailed):
    discard revisionProposalFromJsonStrict(readFixture("revision_proposal_bad_empty_claim.json"))

  let rpol = reflectionPolicyFromJsonStrict("""{
    "max_identical_revises": 1,
    "max_attempts": 3,
    "on_exhausted": "escalate_user"
  }""")
  doAssert rpol.maxIdenticalRevises == 1 and rpol.onExhausted == reaEscalateUser
  doAssert reflectionPolicyFromJsonStrict($reflectionPolicyToJson(rpol)) == rpol

  # PrepOrder, Seed, RepoMap roundtrip + negative
  let po = prepOrderFromJsonStrict(readFixture("prep_order_ok.json"))
  doAssert po.maxInputTokens == 4096
  doAssert prepOrderFromJsonStrict($prepOrderToJson(po)) == po
  expectFactoryErr(fecValidationFailed):
    discard prepOrderFromJsonStrict(readFixture("prep_order_bad_tokens.json"))

  let sd = seedFromJsonStrict(readFixture("seed_ok.json"))
  doAssert $sd.seedId == "seed-001" and sd.binding.provider == "gemini"
  doAssert seedFromJsonStrict($seedToJson(sd)) == sd
  doAssert "Implement compute_stats(nums)" in seedRenderText(sd)

  let rm = repoMapFromJsonStrict(readFixture("repo_map_ok.json"))
  doAssert $rm.rootRef == "snap-sha256-001" and rm.entries.len == 1
  doAssert repoMapFromJsonStrict($repoMapToJson(rm)) == rm

  # AgentSpec.context default init & AgentHandle Seed/string invoke
  let specDefault = AgentSpec(roleId: roleId("impl"), binding: ModelBinding(provider: "gemini", model: "gemini-2.5-flash"))
  doAssert specDefault.context.maxInputTokens == 0
  let handleSeed = AgentHandle(
    run: proc(s: Seed): AgentResult = AgentResult(ok: true, status: "ok", rawText: seedRenderText(s))
  )
  doAssert handleSeed.invoke(sd).ok
  doAssert handleSeed.invoke("hello prompt").rawText == "hello prompt"

  # Pure .keys parsing, secret redaction, and integer micro-USD pricing (synthetic only)
  let keysParsed = parseKeysContent("""
# comment
export GEMINI_API_KEY="AIzaSyFakeSyntheticKey123456" # inline comment
OPENAI_API_KEY='sk-proj-FakeOpenAIKey987654'
""")
  doAssert keysParsed.getOrDefault("GEMINI_API_KEY", "") == "AIzaSyFakeSyntheticKey123456"
  doAssert keysParsed.getOrDefault("OPENAI_API_KEY", "") == "sk-proj-FakeOpenAIKey987654"

  let rawKeysParsed = parseKeysContent("AIzaSyRawLineSyntheticKey000111\n")
  doAssert rawKeysParsed.getOrDefault("GEMINI_API_KEY", "") == "AIzaSyRawLineSyntheticKey000111"

  let redacted = redactSecrets(
    "err GEMINI_API_KEY=AIzaSySecret1234567890 x-goog-api-key: AIzaSySecret1234567890 Authorization: Bearer sk-secret-1234567890 custom",
    ["custom-secret-token"]
  )
  doAssert "AIzaSySecret" notin redacted
  doAssert "sk-secret" notin redacted
  doAssert "GEMINI_API_KEY=[REDACTED]" in redacted
  doAssert "x-goog-api-key: [REDACTED]" in redacted
  doAssert "Bearer [REDACTED]" in redacted

  let gFlash = estimateCostMicroUsd("gemini", "gemini-2.5-flash", 1_000_000, 1_000_000)
  doAssert gFlash.known and gFlash.microUsd == 2_800_000'i64 and gFlash.accountingKind == "estimated"
  let gProHi = estimateCostMicroUsd("gemini", "gemini-2.5-pro", 300_000, 10_000)
  doAssert gProHi.known and gProHi.microUsd == 900_000'i64
  let localUnknown = estimateCostMicroUsd("ollama", "llama3.2", 500, 200)
  doAssert not localUnknown.known and localUnknown.accountingKind == "unknown"
  let localZero = estimateCostMicroUsd("ollama", "llama3.2", 500, 200, localOnly = true)
  doAssert localZero.known and localZero.microUsd == 0'i64 and localZero.accountingKind == "reported"
  let unknownM = estimateCostMicroUsd("gemini", "unknown-future-model", 100, 50)
  doAssert not unknownM.known and unknownM.accountingKind == "unknown"

  # Iteration 2 regressions: PrepOrder budget invariant, unsafe paths, BOM, header redaction,
  # normalizeChangeSetProposal ops:[] + changes with foReplace.
  for badPrep in [
    """{"schema":"nimfactory.prep-order/0.2","stage":"i","purpose":"p","max_input_tokens":1024,"output_reserve_tokens":1024}""",
    """{"schema":"nimfactory.prep-order/0.2","stage":"i","purpose":"p","max_input_tokens":1024,"output_reserve_tokens":2048}"""
  ]:
    expectFactoryErr(fecValidationFailed):
      discard prepOrderFromJsonStrict(badPrep)

  for badRelPath in ["ok\0bad", ".", "./", "dir/", "dir\\", "a/."]:
    expectFactoryErr(fecValidationFailed):
      discard changeSetProposalFromJson(%*{
        "schema": "nimfactory.changeset/0.2",
        "step_id": "s-1",
        "ops": [{"kind": "create", "path": badRelPath, "content": "x"}]
      })
    expectFactoryErr(fecValidationFailed):
      discard repoMapFromJson(%*{
        "schema": "nimfactory.repo-map/0.2",
        "root_ref": "snap-1",
        "budget_tokens": 100,
        "used_tokens": 10,
        "truncated": false,
        "entries": [{
          "path": badRelPath,
          "language": "python",
          "symbols": [],
          "byte_size": 10,
          "est_tokens": 3,
          "score": 1.0
        }]
      })

  let normEmptyOpsChanges = normalizeChangeSetProposal(%*{
    "step_id": "s-fallback",
    "ops": [],
    "changes": [
      {"path": "src/main.py", "kind": "foReplace", "content": "print(42)\n"}
    ]
  })
  doAssert normEmptyOpsChanges.ops.len == 1
  doAssert normEmptyOpsChanges.ops[0].kind == foReplace
  doAssert normEmptyOpsChanges.ops[0].path == "src/main.py"

  let bomParsed = parseKeysContent("\xEF\xBB\xBFGEMINI_API_KEY=AIzaSyBomSyntheticKey123456\n")
  doAssert bomParsed.getOrDefault("GEMINI_API_KEY", "") == "AIzaSyBomSyntheticKey123456"

  let redBracket = redactSecrets("header[x-goog-api-key: opaque-bracket-secret]")
  doAssert "opaque-bracket-secret" notin redBracket
  doAssert "header[x-goog-api-key: [REDACTED]]" == redBracket

  let redParen = redactSecrets("header(x-goog-api-key: opaque-paren-secret)")
  doAssert "opaque-paren-secret" notin redParen
  doAssert "header(x-goog-api-key: [REDACTED])" == redParen

  let redJson = redactSecrets("""{"x-goog-api-key": "opaque-json-secret", 'x-api-key': 'opaque-anth-secret'}""")
  doAssert "opaque-json-secret" notin redJson
  doAssert "opaque-anth-secret" notin redJson
  doAssert """"x-goog-api-key": "[REDACTED]"""" in redJson
  doAssert "'x-api-key': '[REDACTED]'" in redJson

echo "test_contracts_v02: ok"
