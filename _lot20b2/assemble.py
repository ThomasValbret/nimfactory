"""Temporary, base-pinned assembly; this file never enters the final tree."""
from pathlib import Path
import subprocess
import sys

BASE = "391ba6359ef2f26cfff3f2aa56b3d435cf44c187"
source, dest = map(Path, sys.argv[1:])
BLOBS = {
 "src/nimfactory/project/types.nim":"51e30751ab14ce6f1b8e56a1365cb62312c2393f",
 "src/nimfactory/project/pipeline.nim":"f03da3fd5de0e9e56a10fff79eb8f80c932108b0",
 "src/nimfactory/application/project_command.nim":"0387fa5f380ccf57d18b08ba42ddcde72d668aea",
 "src/nimfactory/contracts/campaign.nim":"31b1b69afce0b1ce20f166d079fb9066db4d754e",
 "src/nimfactory/application/campaign.nim":"d24fcdfc8b091e3be477bafab0ebb572778086c0",
 "src/nimfactory/cli/cli.nim":"7aeccd29b41d35508346bd4c5315fe07f3be3cc8",
 "scripts/test_campaigns.sh":"d95f58fcb3fe1d519163465e8ee387b1ccf121c9",
}
NEW = ["src/nimfactory/project/verifier_repair.nim", "tests/project/test_verifier_repair.nim",
       "tests/service/test_verifier_repair_cli.py", "tests/f0/test_verifier_repair_campaign.nim",
       "docs/deliveries/OMNITEST_20B2_BOUNDED_VERIFIER_REPAIR.md"]
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=dest,text=True).strip() == BASE
text = {}
for path, sha in BLOBS.items():
    actual = subprocess.check_output(["git","hash-object",path],cwd=dest,text=True).strip()
    assert actual == sha, (path,actual,sha)
    text[path] = (dest/path).read_text()
for path in NEW:
    assert not (dest/path).exists(), path
    text[path] = (source/path).read_text()

def replace(path, old, new, count=1):
    actual = text[path].count(old)
    assert actual == count, (path, old[:120], actual, count)
    text[path] = text[path].replace(old,new)

p = "src/nimfactory/project/types.nim"
replace(p, "    deliveryEffect*: JsonNode", "    verifierRepair*: JsonNode       ## Host-only durable single-cycle claim, never model input.\n    deliveryEffect*: JsonNode")
replace(p, '  if not d.deliveryEffect.isNil and d.deliveryEffect.kind != JNull:\n', '  if not d.verifierRepair.isNil and d.verifierRepair.kind != JNull:\n    result["verifier_repair"] = d.verifierRepair\n  if not d.deliveryEffect.isNil and d.deliveryEffect.kind != JNull:\n')
replace(p, '  let de = j{"delivery_effect"}\n', '  let vr = j{"verifier_repair"}\n  if not vr.isNil and vr.kind != JNull:\n    result.verifierRepair = vr\n  let de = j{"delivery_effect"}\n')

p = "src/nimfactory/project/verifier_repair.nim"
replace(p, '  for step in next.steps.mitems:\n    let oldKey = step.mandateKey\n', '  var copiedMandates: seq[string]\n  for step in next.steps.mitems:\n    let oldKey = step.mandateKey\n')
replace(p, '''    if not next.mandates{newKey}.isNil:
      result.reason = "mandate_key_collision"
      return
    # Several steps may share a mandate; copy once without broadening it.
    let copied = next.mandates[oldKey].copy()
    copied["plan_version"] = %newVersion
    next.mandates[newKey] = copied
''', '''    if oldKey notin copiedMandates:
      if not next.mandates{newKey}.isNil:
        result.reason = "mandate_key_collision"
        return
      let copied = next.mandates[oldKey].copy()
      copied["plan_version"] = %newVersion
      next.mandates[newKey] = copied
      copiedMandates.add(oldKey)
''')
replace(p, '''  if repairPlanFingerprint(doc) != r{"plan_sha256"}.getStr:
    return "verifier_repair_plan_changed"
''', '''  for step in doc.steps:
    if doc.mandates{step.mandateKey}.isNil:
      return "verifier_repair_plan_changed"
  try:
    if repairPlanFingerprint(doc) != r{"plan_sha256"}.getStr:
      return "verifier_repair_plan_changed"
  except CatchableError:
    return "verifier_repair_plan_changed"
''')
text[p] += '''
proc verifierRepairProjection*(doc: ProjectDoc): JsonNode =
  ## Public identity only; full original observations stay in private evidence.
  result = newJObject()
  let r = doc.verifierRepair
  if r.isNil or r.kind != JObject: return
  for key in ["schema", "attempts", "from_version", "to_version", "writer_step",
      "verifier_step", "coder_mode", "source_hash", "evidence_sha256", "plan_sha256",
      "affected_steps", "provider_calls_at_scheduling", "qualification_claim"]:
    if r.hasKey(key): result[key] = r[key].copy()
'''

p = "src/nimfactory/project/pipeline.nim"
replace(p, "import ./deterministic_step\n", "import ./deterministic_step\nimport ./verifier_repair\n")
replace(p, "    pauseAfterStep*: bool", "    verifierRepair*: bool      ## Explicit host authorization; at most one durable cycle.\n    pauseAfterStep*: bool")
for name in ("projectRun", "projectStatus"):
    anchor = f"proc {name}*(store: RunStore; req: ProjectRequest): ProjectReport =\n"
    replace(p, anchor, anchor + '''  defer:
    if not result.report.isNil and result.report.kind == JObject and
        verifierRepairConsumed(result.doc):
      result.report["verifier_repair"] = verifierRepairProjection(result.doc)
''')
replace(p, '''    if result.doc.revisePlanPending or result.doc.recoveryExhausted:
      if autoRevises < maxAutoRevises:
''', '''    let repairGuard = verifierRepairRunGuard(result.doc, req.verifierRepair, reqMut.coderMode)
    if repairGuard.len > 0:
      result.ok = false
      result.verdict = repairGuard
      result.message = "bounded verifier repair requires inspection or explicit revision"
      result.providerCallsThisCommand = totalProvider
      result.apiCallsThisCommand = totalApi
      result.report = reportBase("run", result.doc)
      result.report["interventions"] = interventions
      result.report["provider_calls_this_command"] = %totalProvider
      result.report["api_calls_this_command"] = %totalApi
      return

    if result.doc.revisePlanPending or result.doc.recoveryExhausted:
      if autoRevises < maxAutoRevises:
''')
replace(p, '''      if autoRevises < maxAutoRevises and
         (stepped.doc.revisePlanPending or stepped.doc.recoveryExhausted):
''', '''      if stepped.verdict == "deterministic_verify_failed" and req.verifierRepair and
          not req.pauseAfterStep and maxSteps - stepIdx >= 2 and autoRevises < maxAutoRevises:
        let current = loadProject(store, req.projectId)
        if current.ok and current.doc.currentPlanVersion == stepped.doc.currentPlanVersion and
            not automaticProviderRecoveryRequired(current.doc) and
            dirExists(current.doc.acceptedTreeRef):
          let liveHash = treeFingerprint(current.doc.acceptedTreeRef)
          let proposal = proposeVerifierRepair(current.doc, actionable.step.id,
            stepped.verify, liveHash, true, reqMut.coderMode)
          if proposal.ok:
            let admission = validatePlanNode(proposal.plan, current.doc.cwd)
            if admission.ok and treeFingerprint(current.doc.acceptedTreeRef) == liveHash:
              if not store.heartbeat(runKey, runAcq.lease, runTtlMs):
                runLeaseHeld = false
                result.ok = false
                result.verdict = "lease_conflict"
                result.message = "run lease lost before scheduling verifier repair"
                result.report = reportBase("run", current.doc)
                result.report["interventions"] = interventions
                return
              var scheduled = ProjectReport(ok:true, command:"run", projectId:req.projectId,
                doc:proposal.doc, verdict:"verifier_repair_scheduled",
                message:"one durable repair cycle; original controls unchanged")
              commitProjectDoc(store, scheduled.doc, runKey, runAcq.lease,
                expectedPlanVersion = current.doc.currentPlanVersion,
                eventKind = "project.verifier_repair_scheduled",
                eventPayload = verifierRepairProjection(scheduled.doc))
              # The durable claim precedes every subsequent model call. Failure
              # to write a private export never rolls back the consumed slot.
              let version = $scheduled.doc.currentPlanVersion
              discard writeArtifact(req.artifactDir, "verifier_repair_v" & version & ".json",
                pretty(proposal.receipt))
              discard writeArtifact(req.artifactDir, "plan_v" & version & ".json", pretty(proposal.plan))
              scheduled.report = reportBase("run", scheduled.doc)
              scheduled.report["verifier_repair"] = verifierRepairProjection(scheduled.doc)
              recordIntervention("repair:verifier", scheduled)
              result.doc = scheduled.doc
              inc autoRevises
              if reqMut.expectPlanVersion:
                reqMut.expectedPlanVersion = scheduled.doc.currentPlanVersion
              continue
      if autoRevises < maxAutoRevises and not verifierRepairActive(stepped.doc) and
         (stepped.doc.revisePlanPending or stepped.doc.recoveryExhausted):
''')
replace(p, '      if stepped.recoveryAttempted and\n', '      if stepped.recoveryAttempted and not verifierRepairActive(stepped.doc) and\n')
replace(p, '      let forbidSeal = nativeRecoveryBlocksSeal(stepped.report{"native_recovery"}) or\n', '      let forbidSeal = verifierRepairActive(stepped.doc) or\n        nativeRecoveryBlocksSeal(stepped.report{"native_recovery"}) or\n')

p = "src/nimfactory/application/project_command.nim"
replace(p, '                "materialization", "delivery_verdict", "max_workflow_steps",\n', '                "materialization", "delivery_verdict", "max_workflow_steps", "verifier_repair",\n')
replace(p, '    if work.refinement.len > 0:\n      p["refinement"] = %work.refinement\n', '    if work.verifierRepair: p["verifier_repair"] = %true\n    if work.refinement.len > 0:\n      p["refinement"] = %work.refinement\n')
replace(p, '  if not p.isNil and p.kind == JObject:\n', '''  if not p.isNil and p.kind == JObject:
    if p.hasKey("verifier_repair"):
      if p["verifier_repair"].kind != JBool or
          env.kind notin [RunCommand, ResumeCommand, PauseAfterStepCommand]:
        raise newFactoryError(fecValidationFailed,
          "verifier_repair requires a boolean on a run or resume command", phase = "command")
      result.verifierRepair = p["verifier_repair"].getBool
''')

p = "src/nimfactory/contracts/campaign.nim"
replace(p, '    verifyDelivery*: bool\n', '    verifyDelivery*: bool\n    verifierRepair*: bool ## Explicit bounded behavior repair; sealed separately.\n')
replace(p, '  if scenario.verifyDelivery: result["verify_delivery"] = %true\n', '''  if scenario.verifyDelivery: result["verify_delivery"] = %true
  if scenario.verifierRepair:
    if scenario.recovery.supplied or scenario.localEditsDir.len > 0 or scenario.amendment.len > 0:
      invalid("verifier_repair cannot combine with recovery inputs, edits or amendments")
    result["verifier_repair"] = %true
''')
replace(p, '    "local_edits_dir", "amendment", "recovery"], "scenario")\n', '    "local_edits_dir", "amendment", "recovery", "verifier_repair"], "scenario")\n')
replace(p, '  if node.hasKey("recovery"):\n', '  if node.hasKey("verifier_repair"):\n    result.verifierRepair = requireBoolField(node, "verifier_repair", "scenario")\n  if node.hasKey("recovery"):\n')
replace(p, 'initHashSet[(string, bool, bool)]()', 'initHashSet[(string, bool, bool, bool)]()')
replace(p, '(scenario.coderMode, scenario.verifyDelivery, scenario.recovery.supplied)', '(scenario.coderMode, scenario.verifyDelivery, scenario.recovery.supplied, scenario.verifierRepair)', 2)

p = "src/nimfactory/application/campaign.nim"
replace(p, 'if scenario.recovery.supplied: "recovery" else: "end_to_end"', 'if scenario.recovery.supplied: "recovery" elif scenario.verifierRepair: "verifier_repair" else: "end_to_end"', 2)
replace(p, '    case kind\n    of RunCommand, AskPlanCommand:', '    if scenario.verifierRepair and kind in [RunCommand, ResumeCommand]:\n      payload["verifier_repair"] = %true\n    case kind\n    of RunCommand, AskPlanCommand:')

p = "src/nimfactory/cli/cli.nim"
replace(p, '    maxAgentIterations: int\n', '    maxAgentIterations: int\n    verifierRepair: bool\n')
replace(p, '  --delivery-policy build_and_verify|deliver_local_on_success\n', '  --verifier-repair                     opt in to one persistent verifier repair cycle\n  --delivery-policy build_and_verify|deliver_local_on_success\n')
replace(p, '"execute", "reset-status", "allow-paid"]', '"execute", "reset-status", "allow-paid", "verifier-repair"]')
replace(p, '      of "max-agent-iterations":\n', '      of "verifier-repair":\n        if p.val.len > 0: result.err = "--verifier-repair takes no value"\n        else: result.verifierRepair = true\n      of "max-agent-iterations":\n')
replace(p, '  if preq.maxAgentIterations > 0: payload["max_agent_iterations"] = %preq.maxAgentIterations\n', '  if preq.maxAgentIterations > 0: payload["max_agent_iterations"] = %preq.maxAgentIterations\n  if preq.verifierRepair: payload["verifier_repair"] = %true\n')
replace(p, '      preq.maxAgentIterations = o.maxAgentIterations\n', '      preq.maxAgentIterations = o.maxAgentIterations\n      preq.verifierRepair = o.verifierRepair\n')
replace(p, '  if o.cmd != "campaign" and (o.campaignOutput.len', '  if o.verifierRepair and (o.cmd != "project" or o.sub notin ["run", "resume"]):\n    writeHuman("--verifier-repair belongs to project run/resume")\n    return ExitInvalid\n  if o.cmd != "campaign" and (o.campaignOutput.len')

p = "scripts/test_campaigns.sh"
replace(p, '  tests/f0/test_campaign.nim\n', '  tests/f0/test_campaign.nim\n  tests/f0/test_verifier_repair_campaign.nim\n')
replace(p, '  tests/project/test_verifier_recovery_evidence.nim\n', '  tests/project/test_verifier_recovery_evidence.nim\n  tests/project/test_verifier_repair.nim\n')
replace(p, 'python3 -B tests/service/test_campaign_case_bundle_cli.py', 'python3 -B tests/service/test_verifier_repair_cli.py "$ROOT/build/campaign-tests/nimfactory" \\\n  2>&1 | tee build/campaign-tests/logs/test_verifier_repair_cli.log\npython3 -B tests/service/test_campaign_case_bundle_cli.py')

# All expected identities and anchors have passed. Only the explicit allowlist
# is now written and staged; no assembly script or temporary workflow is copied.
for path, value in text.items():
    target = dest/path
    target.parent.mkdir(parents=True,exist_ok=True)
    target.write_text(value)
subprocess.run(["git","diff","--check"],cwd=dest,check=True)
subprocess.run(["git","add","--",*text],cwd=dest,check=True)
staged = subprocess.check_output(["git","diff","--cached","--name-only"],cwd=dest,text=True).splitlines()
assert set(staged) == set(text), staged
print("ASSEMBLY_OK", len(staged), "files")
