## Serial campaign controller. The project command service, RunStore, broker,
## ledger and CheckRunner remain the product's only execution authorities.
import std/[os, strutils, json, algorithm, tables, times, options, tempfiles]
import nimfactory/contracts/[campaign, ports, checks, ids, canonical,
  provider_execution, provider_catalog, validate, errors, repair_input]
import nimfactory/application/[compose, project_command, campaign_state, campaign_broker]
import nimfactory/application/[campaign_build_identity, campaign_delivery]
export campaign_build_identity
import nimfactory/mission/provider
import nimfactory/project/[pipeline, tree_id, types]
import nimfactory/project/store as projectStore
import nimfactory/budget/budget
import nimfactory/artifacts/store
import nimfactory/adapters/checks

const
  CampaignReportSchema* = "nimfactory.campaign-report/0.1"

type
  PreparedCampaign = object
    spec: CampaignSpec
    root, manifestDir: string
    identity, inputs: JsonNode
  SavedEnvironment = seq[tuple[key, value: string]]

proc nowUtc(): string = getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
proc fail(message: string) {.noreturn.} = raise newException(ValueError, message)

proc requireNoSymlinkPath(path: string) =
  ## Check existing ancestors before any mkdir/write, not after copying files.
  ## The session root is already physical; descendant paths may not redirect it.
  var current = absolutePath(normalizedPath(path))
  while current.len > 0:
    if symlinkExists(current): fail("campaign output path contains a symlink: " & current)
    let parent = parentDir(current)
    if parent == current: break
    current = parent

proc privateDir(path: string) =
  requireNoSymlinkPath(path)
  createDir(path)
  setFilePermissions(path, {fpUserRead, fpUserWrite, fpUserExec})

proc writeProjection(path: string; node: JsonNode) =
  requireNoSymlinkPath(path)
  requireNoSymlinkPath(path & ".tmp")
  let temporary = path & ".tmp"
  writeFile(temporary, $node & "\n")
  setFilePermissions(temporary, {fpUserRead, fpUserWrite})
  moveFile(temporary, path)

proc inputPath(base, raw: string): string =
  if raw.len == 0: return ""
  canonicalPath(if raw.isAbsolute: raw else: base / raw)

proc requireRegularFile(path: string) =
  if symlinkExists(path) or not fileExists(path):
    fail("campaign input must be a regular file: " & path)
  let info = getFileInfo(path, followSymlink = false)
  if info.kind != pcFile or info.isSpecial:
    fail("campaign input must be a regular file: " & path)

proc fileIdentity(path: string): JsonNode =
  requireRegularFile(path)
  if getFileSize(path) > 16_000_000: fail("campaign input exceeds 16 MB: " & path)
  %*{"path": path, "sha256": sha256Hex(readFile(path)), "bytes": getFileSize(path)}

proc seedFiles(root: string): JsonNode =
  ## Preserve every regular working file, including dotfiles. Git metadata is
  ## deliberately excluded; a linked worktree must never address its old repo.
  result = newJArray()
  if root.len == 0: return
  if not dirExists(root): fail("campaign seed directory is missing")
  var paths: seq[string]
  var total = 0'i64
  proc visit(dir: string) =
    for kind, path in walkDir(dir):
      let name = extractFilename(path)
      if name == ".git": continue
      when DirSep == '/':
        # The portable manifest uses '/' separators and downstream tools
        # normalize backslashes. Reject an ambiguous component before any
        # path conversion, file identity read or output materialization.
        if '\\' in name: fail("campaign input contains a literal backslash")
      case kind
      of pcDir: visit(path)
      of pcFile:
        requireRegularFile(path)
        paths.add(relativePath(path, root).replace('\\', '/'))
        total += getFileSize(path)
        if paths.len > 100000 or total > 268435456:
          fail("campaign seed exceeds the 100000-file / 256-MB bound")
      else: fail("campaign seed contains a symlink or special entry")
  visit(root)
  paths.sort()
  for rel in paths:
    let path = root / rel
    requireRegularFile(path)
    result.add(%*{"path": rel, "sha256": sha256Hex(readFile(path)),
      "bytes": getFileSize(path), "executable": fpUserExec in getFilePermissions(path)})

proc prepareInputs(manifestPath, rootDir: string): PreparedCampaign =
  let source = canonicalPath(manifestPath)
  requireRegularFile(source)
  if getFileSize(source) > CampaignMaxManifestBytes:
    fail("campaign manifest missing or exceeds 4 MB")
  result.spec = parseCampaignSpec(readFile(source))
  if result.spec.candidateSha != CampaignSourceSha:
    fail("candidate_sha does not match this compiled executable")
  result.root = canonicalPath(rootDir)
  if rootDir.len == 0: fail("campaign requires an output root")
  result.manifestDir = parentDir(source)
  result.inputs = %*{"catalogue": newJNull(), "scenarios": {}}
  if result.spec.catalogPath.len > 0:
    let path = inputPath(result.manifestDir, result.spec.catalogPath)
    if isPathInsideOrEqual(path, result.root):
      fail("catalogue source must be outside the campaign output")
    let identity = fileIdentity(path)
    validateProviderCatalog(parseJsonStrict(readFile(path)))
    result.inputs["catalogue"] = identity
  for scenario in result.spec.scenarios:
    let seed = inputPath(result.manifestDir, scenario.seedDir)
    if seed.len > 0 and (isPathInsideOrEqual(result.root, seed) or isPathInsideOrEqual(seed, result.root)):
      fail("campaign output and seed must be disjoint")
    let oracle = if scenario.oracle.kind == ckOracle:
        fileIdentity(inputPath(result.manifestDir, $scenario.oracle.oracleRef))
      else: newJNull()
    if oracle.kind == JObject and isPathInsideOrEqual(oracle["path"].getStr, result.root):
      fail("oracle source must be outside the campaign output")
    if scenario.verifyDelivery and seed.len > 0 and isPathInsideOrEqual(oracle["path"].getStr, seed):
      fail("delivery oracle must be outside the seed")
    result.inputs["scenarios"][scenario.id] = %*{"seed_root": seed,
      "seed_files": seedFiles(seed), "seed_exclusions": [".git"], "oracle": oracle}
    if scenario.localEditsDir.len > 0:
      let edits = inputPath(result.manifestDir, scenario.localEditsDir)
      if isPathInsideOrEqual(result.root, edits) or isPathInsideOrEqual(edits, result.root):
        fail("campaign output and local edits must be disjoint")
      if isPathInsideOrEqual(oracle["path"].getStr, edits):
        fail("delivery oracle must be outside local edits")
      let files = seedFiles(edits)
      if files.len == 0: fail("campaign local_edits_dir is empty")
      result.inputs["scenarios"][scenario.id]["local_edits"] = %*{"root": edits, "files": files}
  result.identity = %*{"campaign_id": result.spec.id,
    "fingerprint": campaignFingerprint(result.spec),
    "candidate_sha": CampaignSourceSha, "source_tree": CampaignSourceTree,
    "build_clean": CampaignBuildClean, "binary_sha256": sha256Hex(readFile(getAppFilename())),
    "manifest": campaignToJson(result.spec), "inputs": result.inputs}

proc copyExact(source, destination, expected: string; executable = false) =
  requireNoSymlinkPath(destination)
  requireRegularFile(source)
  let content = readFile(source)
  if sha256Hex(content) != expected: fail("campaign input changed while copying")
  privateDir(parentDir(destination))
  if symlinkExists(destination): fail("campaign snapshot must not be a symlink")
  if fileExists(destination):
    requireRegularFile(destination)
    if sha256Hex(readFile(destination)) != expected: fail("campaign snapshot changed")
    return
  writeFile(destination, content)
  setFilePermissions(destination, if executable: {fpUserRead, fpUserWrite, fpUserExec}
                                else: {fpUserRead, fpUserWrite})

proc frozenOracle(prepared: PreparedCampaign; scenario: CampaignScenario): CheckSpec =
  result = scenario.oracle
  if result.kind != ckOracle: return
  let info = prepared.inputs["scenarios"][scenario.id]["oracle"]
  let original = info["path"].getStr
  let destination = prepared.root / "inputs" / ("oracle-" & scenario.id & splitFile(original).ext)
  result.oracleRef = artifactRef(destination)
  for arg in result.cmd.mitems:
    if arg == $scenario.oracle.oracleRef or arg == original: arg = destination

proc materializeInputs(prepared: PreparedCampaign) =
  privateDir(prepared.root / "inputs")
  let cat = prepared.inputs["catalogue"]
  if cat.kind == JObject:
    copyExact(cat["path"].getStr, prepared.root / "inputs/catalogue.json", cat["sha256"].getStr)
  for scenario in prepared.spec.scenarios:
    let info = prepared.inputs["scenarios"][scenario.id]
    let seed = prepared.root / "inputs" / ("seed-" & scenario.id)
    privateDir(seed)
    for item in info["seed_files"]:
      copyExact(info["seed_root"].getStr / item["path"].getStr, seed / item["path"].getStr,
        item["sha256"].getStr, item["executable"].getBool)
    if seedFiles(seed) != info["seed_files"]: fail("campaign seed snapshot differs")
    if info.hasKey("local_edits"):
      let edits = prepared.root / "inputs" / ("edits-" & scenario.id)
      for item in info["local_edits"]["files"]:
        let rel = item["path"].getStr
        copyExact(info["local_edits"]["root"].getStr / rel, edits / rel,
          item["sha256"].getStr, item["executable"].getBool)
      if seedFiles(edits) != info["local_edits"]["files"]: fail("local edit snapshot differs")
    if info["oracle"].kind == JObject:
      copyExact(info["oracle"]["path"].getStr, $frozenOracle(prepared, scenario).oracleRef,
        info["oracle"]["sha256"].getStr, true)
  writeProjection(prepared.root / "manifest.json", campaignToJson(prepared.spec))

proc managedEnv(key: string): bool =
  (key.startsWith("NIMFACTORY_") and key notin
    ["NIMFACTORY_ALLOW_NETWORK", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_KEYS_FILE"]) or
    key.startsWith("NF_")

proc isolateGit(): SavedEnvironment =
  # Never inherit an operator's Git worktree, index, signing or hook configuration.
  for key, value in envPairs():
    if key.startsWith("GIT_"): result.add((key, value))
  for item in result: delEnv(item.key)
  putEnv("GIT_CONFIG_NOSYSTEM", "1")
  putEnv("GIT_CONFIG_GLOBAL", "/dev/null")
  putEnv("GIT_TERMINAL_PROMPT", "0")

proc restoreGit(saved: SavedEnvironment) =
  for key in ["GIT_CONFIG_NOSYSTEM", "GIT_CONFIG_GLOBAL", "GIT_TERMINAL_PROMPT"]: delEnv(key)
  for item in saved: putEnv(item.key, item.value)

proc enterEnvironment(target: CampaignTarget; prepared: PreparedCampaign; trace: string): SavedEnvironment =
  var keys: seq[string]
  for key, value in envPairs():
    if managedEnv(key):
      result.add((key, value))
      keys.add(key)
  for key in keys: delEnv(key)
  putEnv("NIMFACTORY_PROVIDER", target.provider)
  putEnv("NIMFACTORY_MODEL", target.model)
  putEnv("NIMFACTORY_BASE_URL", target.baseUrl)
  putEnv("NIMFACTORY_GENERATION_OPTIONS", $providerExecutionOptionsToJson(target.generation))
  putEnv("NIMFACTORY_LOCAL_ONLY", if target.localOnly: "1" else: "0")
  # Even a missing catalogue is explicit: never use historical fallback prices.
  putEnv("NIMFACTORY_PROVIDER_CATALOG", prepared.root / "inputs/catalogue.json")
  putEnv("NIMFACTORY_COMPACT_PLANNING", "1")
  # Freeze recovery policy in the manifest, not inherited operator environment.
  if target.planFormatRepair: putEnv("NIMFACTORY_PLAN_FORMAT_REPAIR", "1")
  putEnv("NF_CHECK_NETWORK", "closed")
  if trace.len > 0: putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", trace)

proc leaveEnvironment(saved: SavedEnvironment) =
  var keys: seq[string]
  for key, _ in envPairs():
    if managedEnv(key): keys.add(key)
  for key in keys: delEnv(key)
  for item in saved: putEnv(item.key, item.value)

proc targetBinding(target: CampaignTarget): ModelBinding =
  ModelBinding(provider: target.provider, model: target.model, baseUrl: target.baseUrl,
    generation: target.generation)

proc campaignSchedule(spec: CampaignSpec): seq[int] =
  ## Indices in the immutable target-major journal. Preparation and execution
  ## share this schedule. Every gate runs before any main, as in older plans.
  let width = spec.scenarios.len
  for phase in ["prequal", "main"]:
    if phase == "main" and spec.scenarioRounds.len > 0:
      for id in spec.scenarioRounds:
        for j, scenario in spec.scenarios:
          if scenario.id == id:
            for i in 0..<spec.targets.len: result.add(i * width + j)
            break
    else:
      for i in 0..<spec.targets.len:
        for j, scenario in spec.scenarios:
          if scenario.phase == phase: result.add(i * width + j)

proc initialState(prepared: PreparedCampaign): JsonNode =
  result = %*{"schema": CampaignReportSchema, "campaign_id": prepared.spec.id,
    "fingerprint": prepared.identity["fingerprint"], "candidate_sha": CampaignSourceSha,
    "source_tree": CampaignSourceTree, "binary_sha256": prepared.identity["binary_sha256"],
    "mode": prepared.spec.mode, "status": "prepared", "ok": true,
    "root": prepared.root, "created_at": nowUtc(), "cases": [], "targets": [],
    "budget_authority": "BudgetLedger", "invoice_claim": false,
    "execution": "serial", "resume_unknown_policy": "stop_without_replay"}
  if prepared.spec.isolateTargets: result["isolate_targets"] = %true
  for target in prepared.spec.targets:
    result["targets"].add(%*{"id": target.id,
      "configuration_fingerprint": campaignTargetFingerprint(target),
      "selection": campaignTargetToJson(target), "prequalification": "not_run"})
    for slot, scenario in prepared.spec.scenarios:
      let key = sha256Hex(target.id & "/" & scenario.id)[0..23]
      result["cases"].add(%*{"id": key, "target_id": target.id, "scenario_id": scenario.id,
        "phase": scenario.phase, "configuration_fingerprint": campaignTargetFingerprint(target),
        "track": (if scenario.recovery.supplied: "recovery" else: "end_to_end"),
        "verify_delivery": scenario.verifyDelivery, "coder_mode": scenario.coderMode,
        "project_id": "campaign-" & key, "command_id": "campaign-" & key & "-run",
        "status": "not_run", "qualified": false})
      if prepared.spec.series.len > 0:
        result["cases"][result["cases"].len - 1]["series"] = %(slot + 1)
      if scenario.preDeliveryOracle:
        let row = result["cases"][result["cases"].len - 1]
        row["pre_delivery_oracle_required"] = %true
        row["pre_delivery_oracle_binding"] = %*{"check_id": $scenario.oracle.checkId,
          "oracle_sha256":prepared.inputs["scenarios"][scenario.id]["oracle"]["sha256"]}
      if scenario.transactionalDeliveryOracle:
        result["cases"][result["cases"].len - 1]["transactional_delivery_oracle_required"] = %true
      if scenario.verifierRepair:
        result["cases"][result["cases"].len - 1]["verifier_repair_authorized"] = %true
      if prepared.spec.isolateTargets:
        result["cases"][result["cases"].len - 1]["transport_target_fingerprint"] =
          %campaignTransportFingerprint(target)

  if prepared.spec.scenarioRounds.len > 0:
    for position, index in campaignSchedule(prepared.spec):
      result["cases"][index]["schedule_position"] = %(position + 1)

proc save(session: CampaignSession; state: JsonNode) =
  state["updated_at"] = %nowUtc()
  saveCampaignState(session, state)
  # Convenience projection only; resume always reads RunStore instead.
  writeProjection(session.root / "summary.json", state)

proc admission(prepared: PreparedCampaign): JsonNode =
  result = newJArray()
  for target in prepared.spec.targets:
    let saved = enterEnvironment(target, prepared, "")
    try:
      let error = campaignBindingAdmissionError(targetBinding(target), prepared.spec.mode == "strict")
      if error.len > 0: result.add(%*{"target_id": target.id, "reason": error})
    finally: leaveEnvironment(saved)

proc validateSchedule(state, expected: JsonNode) =
  ## Reject any changed or missing slot before the first send. In particular,
  ## a later damaged slot must not be discovered after paying for earlier ones.
  if state{"isolate_targets"} != expected{"isolate_targets"}:
    fail("campaign target isolation policy differs")
  let rows = state{"cases"}
  if rows.isNil or rows.kind != JArray or rows.len != expected["cases"].len:
    fail("campaign case count differs")
  for i, row in rows.getElems:
    let original = expected["cases"][i]
    for key in ["id","target_id","scenario_id","phase","configuration_fingerprint","track",
                "verify_delivery","coder_mode","project_id","command_id","schedule_position","series",
                "transport_target_fingerprint","verifier_repair_authorized","pre_delivery_oracle_required",
                "pre_delivery_oracle_binding","transactional_delivery_oracle_required"]:
      if row{key} != original{key}: fail("campaign case identity or schedule differs")

proc prepareCampaign*(manifestPath, rootDir: string): JsonNode =
  let prepared = prepareInputs(manifestPath, rootDir)
  let expected = initialState(prepared)
  let session = openCampaignSession(prepared.root, prepared.identity, expected)
  defer: closeCampaignSession(session)
  validateSchedule(session.state, expected)
  materializeInputs(prepared)
  result = session.state.copy()
  result["admission_blockers"] = admission(prepared)
  result["admitted"] = %(result["admission_blockers"].len == 0)
  if result["status"].getStr == "prepared":
    result["ok"] = result["admitted"]
  result["inference_calls_this_command"] = %0
  save(session, result)

proc unresolved(snapshot: JsonNode; scope = ""; quarantined: JsonNode = nil): bool =
  if not quarantineIntact(snapshot{"reservations"}, quarantined): return true
  for row in snapshot{"reservations"}:
    if row{"state"}.getStr in ["reserved", "unknown"] and
        outsideQuarantine(row, scope, quarantined): return true

proc isolateProviderFailure(row, snapshot, quarantined: JsonNode; scope, activeScope: string;
                            target: CampaignTarget; isolateTargets: bool): bool =
  ## Only a captured failure in a private case with an intact destination.
  ## Never replay the failed series (legacy) or series/transport target (opt-in).
  if scope.len == 0 or row{"transactional_delivery_uncertain"}.getBool or
      row.hasKey("case_exception") or row{"engine_ok"}.getBool(true) or
      row{"destination_delivered"}.getBool(true) or not row{"owner_work_preserved"}.getBool or
      row{"trace","transport","class"}.getStr notin ["http_error","transport_unknown",
        "empty_body","provider_error_after_http","usage_incomplete"]: return false
  let ordinal = row{"trace","transport","ordinal"}.getInt
  let calls = row{"invocations"}.getElems
  if ordinal notin 1..calls.len: return false
  let call = calls[ordinal-1]
  if call{"outcome"}.getStr != "unknown" or not call{"delegate_invoked"}.getBool or
      call{"attempt_id"}.getStr.len == 0 or
      call{"halt_reason"}.getStr notin ["provider_cost_unknown","provider_usage_incomplete",
                                       "provider_outcome_unknown"]: return false
  if isolateTargets:
    let selection = campaignTargetSelection(target)
    let binding = campaignBindingFingerprint(selection,
      providerExecutionOptionsToJson(target.generation), target.boundedGenerationLimits)
    if row{"transport_target_fingerprint"}.getStr != campaignTransportFingerprint(target) or
        call{"request","selection"} != selection or
        call{"target_binding_fingerprint"}.getStr != binding: return false
    # The completed transport capture was already matched to this invocation.
    # Require its admitted effective selection as well as the wrapper binding.
    try:
      let receipt = providerExecutionReceiptFromJson(call{"provider_execution"})
      if not receipt.admitted or receipt.effective.selection.provider != target.provider or
          receipt.effective.selection.model != target.model or
          receipt.effective.selection.baseUrl != target.baseUrl: return false
    except CatchableError: return false
  if not quarantineIntact(snapshot{"reservations"}, quarantined): return false
  let project = scope & "/" & row["project_id"].getStr
  var pending: JsonNode
  for res in snapshot{"reservations"}:
    if res{"state"}.getStr notin ["reserved","unknown"] or
        not outsideQuarantine(res, activeScope, quarantined): continue
    let leaf = res{"scope_path"}.getStr
    if not pending.isNil or res{"state"}.getStr != "unknown" or
        (leaf != project and not leaf.startsWith(project & "/")) or
        res{"scope_path"} != call{"budget_scope"} or res{"attempt_id"} != call{"attempt_id"}:
      return false
    pending = res
  if pending.isNil: return false
  quarantined.add(pending.copy())
  true

proc ledgerCheckpoint(root: string): JsonNode =
  ## Integrity evidence of the existing authority, not a second accounting store.
  let directory = root / "budget.ledger"
  requireNoSymlinkPath(directory)
  result = newJObject()
  for name in ["state.json", "journal.ndjson"]:
    let path = directory / name
    requireNoSymlinkPath(path)
    requireRegularFile(path)
    result[name] = %*{"bytes": getFileSize(path), "sha256": sha256Hex(readFile(path))}

proc observeBudget(state: JsonNode; ledger: FileBudgetLedger) =
  state["budget"] = ledger.snapshot()
  state["budget_checkpoint"] = ledgerCheckpoint(state["root"].getStr)

proc campaignBudgetScope(snapshot: JsonNode; name = "default"): JsonNode =
  for scope in snapshot{"scopes"}.getElems:
    if scope{"scope"}.getStr == name:
      return scope.copy()
  newJNull()

proc persistedProgress(session: CampaignSession; projectId: string): JsonNode =
  ## Observe the actual journal, never infer completed tasks from model output.
  ## Absence or an unreadable journal is not a zero-step success.
  try:
    let loaded = projectStore.loadProject(session.store, projectId)
    if not loaded.ok: return newJNull()
    let counts = %*{"pending":0,"running":0,"interrupted":0,"done":0,"blocked":0}
    for step in loaded.doc.steps:
      let key = $step.status
      if not counts.hasKey(key): return newJNull()
      counts[key] = %(counts[key].getInt + 1)
    return %*{"plan_version":loaded.doc.currentPlanVersion,
      "step_counts":counts,"last_verdict":loaded.doc.lastVerdict,
      "next_action":loaded.doc.nextAction}
  except CatchableError:
    return newJNull()

proc brokerCapture(path: string): tuple[intent, completion, exchange: JsonNode] =
  ## Read each payload once. Both qualification and offline diagnosis require
  ## the broker's hashes and exactly one SDK exchange for the same attempt.
  let intentRaw = readFile(path / "intent.json")
  let exchangesRaw = readFile(path / "exchanges.jsonl")
  let completion = parseJsonStrict(readFile(path / "completion.json"))
  if completion{"captured_exchanges"}.getInt != 1 or
      completion{"capture_status"}.getStr != "captured" or
      completion{"capture_errors"}.getInt != 0: fail("incomplete broker capture")
  if completion{"intent_sha256"}.getStr != sha256Hex(intentRaw) or
      completion{"exchanges_sha256"}.getStr != sha256Hex(exchangesRaw):
    fail("broker capture fingerprint mismatch")
  let intent = parseJsonStrict(intentRaw)
  var exchange: JsonNode
  for line in exchangesRaw.splitLines:
    if line.strip.len == 0: continue
    if not exchange.isNil: fail("physical exchange count differs")
    exchange = parseJsonStrict(line)
  if exchange.isNil: fail("physical exchange count differs")
  (intent, completion, exchange)

proc unsettledTransport(traceDir: string; invocations: JsonNode): JsonNode =
  ## A diagnostic only. Never infer usage, cost, a safe retry or success
  ## from an HTTP status. No paths, messages, identifiers or bodies escape.
  result = newJNull()
  try:
    var ordinal = 0
    var item: JsonNode
    for i, invocation in invocations.getElems:
      if invocation{"outcome"}.getStr == "unknown":
        ordinal = i + 1
        item = invocation
        break
    if item.isNil or not item{"delegate_invoked"}.getBool: return
    let id = item{"attempt_id"}.getStr
    if id.len == 0: return
    var found = newJNull()
    for kind, path in walkDir(traceDir):
      if kind != pcDir or not extractFilename(path).startsWith("broker-"): continue
      let (intent, completion, exchange) = brokerCapture(path)
      if intent{"factory_attempt_id"}.getStr != id: continue
      if found.kind != JNull or exchange{"runId"}.getStr != id or
          completion{"broker_code"} != item{"code"} or completion{"broker_status"} != item{"status"} or
          completion{"provider_execution"} != item{"provider_execution"} or
          completion{"cost_known"} != item{"cost_known"} or
          completion{"provider_usage"} != item{"provider_usage"}: return
      let status = exchange{"httpCode"}.getInt(-1)
      let outcome = exchange{"outcome"}.getStr
      let requestLen = exchange{"requestBody"}.getStr.len
      let responseLen = exchange{"responseBody"}.getStr.len
      if requestLen == 0 or exchange{"responseBody"}.isNil or
          exchange["responseBody"].kind != JString: return
      var category: string
      if outcome == "unknown" and status == 0 and responseLen == 0:
        category = "transport_unknown"
      elif outcome != "sent" or status notin 100..599: return
      elif status notin 200..299: category = "http_error"
      elif responseLen == 0: category = "empty_body"
      elif item{"code"}.getStr == "provider_error": category = "provider_error_after_http"
      elif not item{"provider_usage","complete_for_token_quote"}.getBool: category = "usage_incomplete"
      else: category = "other_unsettled"
      found = %*{"ordinal":ordinal, "class":category,
        "http_status":(if status == 0: newJNull() else: %status),
        "request_bytes":requestLen, "response_bytes":responseLen,
        "message_count":intent{"messages"}.len, "tool_count":intent{"tools_schema"}.len}
    result = found
  except CatchableError:
    discard

proc traceEvidence(traceDir: string; invocations: JsonNode; target: CampaignTarget): JsonNode =
  result = %*{"complete": false, "issues": [], "physical_exchanges": nil,
    "input_tokens": nil, "output_tokens": nil, "explicit_zero_usage_preserved": true}
  var attempts = initTable[string, JsonNode]()
  let requestedOptions = providerExecutionOptionsToJson(target.generation)
  let requestedSelection = %*{"provider": target.provider,
    "model": target.model, "base_url": target.baseUrl}
  let expectedBindingFingerprint = campaignBindingFingerprint(requestedSelection,
    requestedOptions, target.boundedGenerationLimits)
  try:
    for kind, path in walkDir(traceDir):
      if kind != pcDir or not extractFilename(path).startsWith("broker-"): continue
      let (intent, completion, exchange) = brokerCapture(path)
      let id = intent{"factory_attempt_id"}.getStr
      if id.len == 0 or id in attempts: fail("duplicate or missing trace attempt")
      if exchange{"runId"}.getStr != id or exchange{"outcome"}.getStr != "sent" or
          exchange{"httpCode"}.getInt notin 200..299 or
          exchange{"requestBody"}.getStr.len == 0 or exchange{"responseBody"}.getStr.len == 0:
        fail("physical exchange incomplete or outcome unknown")
      attempts[id] = completion
    if invocations.len == 0: fail("no invocation observed")
    var observed = 0
    var input, output = 0'i64
    for item in invocations:
      if not item{"delegate_invoked"}.getBool: fail("invocation refused before send")
      let id = item{"attempt_id"}.getStr
      if id notin attempts: fail("missing physical exchange")
      if item{"target_binding_fingerprint"}.getStr != expectedBindingFingerprint:
        fail("invocation configuration fingerprint differs")
      let receipt = providerExecutionReceiptFromJson(item["provider_execution"])
      if not receipt.admitted or receipt.requested.selection.provider != target.provider or
          receipt.requested.selection.model != target.model or
          receipt.requested.selection.baseUrl != target.baseUrl or
          receipt.effective.selection.provider != target.provider or
          receipt.effective.selection.model != target.model or
          receipt.effective.selection.baseUrl != target.baseUrl:
        fail("effective provider selection differs")
      let actualOptions = providerExecutionOptionsToJson(receipt.requested.options)
      let mismatch = campaignGenerationMismatch(requestedOptions, actualOptions,
        target.boundedGenerationLimits)
      if mismatch.len > 0: fail("requested generation option differs: " & mismatch)
      for key, value in requestedOptions:
        if item{"request", "options", key} != actualOptions{key}:
          fail("broker request and provider receipt differ: " & key)
      if target.boundedGenerationLimits:
        let effective = providerExecutionOptionsToJson(receipt.effective.options)
        for key in ["max_output_tokens", "timeout_ms"]:
          if requestedOptions.hasKey(key) and
              effective{key} != actualOptions{key}:
            fail("effective generation limit differs from admitted request: " & key)
      let completion = attempts[id]
      if completion{"provider_execution"} != item["provider_execution"] or
          completion{"provider_usage"} != item["provider_usage"] or
          completion{"normalization"} != item["normalization"] or
          completion{"cost_known"} != item["cost_known"] or
          completion{"cost_microusd"} != item["cost_microusd"] or
          completion{"accounting_kind"} != item["accounting_kind"]:
        fail("broker receipts differ from physical capture completion")
      let usage = item["provider_usage"]
      if not usage{"reported"}.getBool or not usage{"complete_for_token_quote"}.getBool:
        fail("usage counters absent or incomplete")
      for key in ["input_tokens", "output_tokens"]:
        if usage{"counters", key}.isNil or usage["counters"][key].kind != JInt or
            usage["counters"][key].getBiggestInt < 0: fail("invalid usage counter")
      if not item{"cost_known"}.getBool: fail("invocation cost is unknown")
      if usage["counters"]["input_tokens"].getBiggestInt > int64.high - input or
          usage["counters"]["output_tokens"].getBiggestInt > int64.high - output:
        fail("usage totals exceed the report integer range")
      input += usage["counters"]["input_tokens"].getBiggestInt
      output += usage["counters"]["output_tokens"].getBiggestInt
      inc observed
      attempts.del(id)
    if attempts.len != 0: fail("unattributed physical exchanges")
    result["physical_exchanges"] = %observed
    result["input_tokens"] = %input
    result["output_tokens"] = %output
    result["complete"] = %true
  except CatchableError as e:
    result["issues"].add(%e.msg)
    result["transport"] = unsettledTransport(traceDir, invocations)

proc proofFiles(root: string): JsonNode =
  result = seedFiles(root)

proc diagnoseCampaign*(rootDir: string): JsonNode =
  ## Works on earlier interrupted campaigns. Reconstruct only from private
  ## artifacts that still match their journal inventory, never run a command.
  let saved = readCampaignState(rootDir)
  result = %*{"schema":"nimfactory.campaign-diagnosis/0.1", "ok":true,
    "inference_calls":0, "cases":[]}
  for i, row in saved{"state","cases"}.getElems:
    if row{"status"}.getStr notin ["unknown","started"]: continue
    var observation = newJNull()
    try:
      let key = sha256Hex(row["target_id"].getStr & "/" & row["scenario_id"].getStr)[0..23]
      let caseRoot = saved["root"].getStr / "cases" / key
      let trace = caseRoot / "trace"
      requireNoSymlinkPath(trace)
      if key == row{"id"}.getStr and caseRoot == row{"case_root"}.getStr and
          row{"trace_files"} != nil and proofFiles(trace) == row["trace_files"]:
        observation = unsettledTransport(trace, row{"invocations"})
    except CatchableError: discard
    result["cases"].add(%*{"job":i+1, "transport":observation})

proc destinationUnchanged(row: JsonNode): bool =
  if not row{"verify_delivery"}.getBool: return true
  let root = row["case_root"].getStr / "cwd"
  requireNoSymlinkPath(root)
  row["destination_files"] == proofFiles(root) and row["destination"] == gitEvidence(root)

proc oracleObservationMatches(row: JsonNode; checked: CheckResult): bool =
  ## Read-only binding of the recorded successful execution, including the
  ## actual observation bytes. Neither a projection flag nor a missing file
  ## may act as evidence of a passing oracle.
  try:
    let binding = row{"pre_delivery_oracle_binding"}
    if checked.kind != ckOracle or checked.status != csExecuted or checked.outcome != coPass or
        $checked.checkId != binding{"check_id"}.getStr or ($checked.observation).len == 0:
      return false
    let observationRoot = row["case_root"].getStr / "oracle-observations"
    requireNoSymlinkPath(observationRoot)
    if not dirExists(observationRoot): return false
    discard proofFiles(observationRoot)
    let artifacts = DirectoryArtifactStore(root:observationRoot)
    let raw = artifacts.read(checked.observation)
    if $checked.observation != "art-sha256-" & sha256Hex(raw): return false
    let observed = parseJsonStrict(raw)
    observed{"kind"}.getStr == "oracle" and observed{"check_id"}.getStr == $checked.checkId and
      observed{"tree_id"}.getStr == $checked.treeRef and observed{"spawn_ok"} == %true and
      observed{"timed_out"} == %false and observed{"exit_code"}.getInt == checked.exitCode and
      not observed{"expect_failures"}.isNil and observed["expect_failures"].kind == JArray and
      observed["expect_failures"].len == 0
  except CatchableError: false

proc preDeliveryProofMatches(row: JsonNode): bool =
  let proof = row{"pre_delivery_oracle"}
  let binding = row{"pre_delivery_oracle_binding"}
  if proof{"schema"}.getStr != "nimfactory.delivery-preflight/0.1" or
      proof{"ok"} != %true or proof{"status"}.getStr != "passed" or
      proof{"project_id"} != row{"project_id"} or
      proof{"plan_version"}.getInt <= 0 or
      proof{"tree_hash"}.getStr.len == 0 or proof{"tree_hash"} != row{"tree_hash"} or
      proof{"source_files"}.isNil or proof["source_files"].kind != JArray or
      proof{"source_files"} != row{"tree_files"} or
      binding{"oracle_sha256"}.getStr.len != 64 or
      proof{"oracle_sha256"} != binding{"oracle_sha256"}: return false
  let persisted = row{"persisted_progress","plan_version"}
  if not persisted.isNil and persisted != proof["plan_version"]: return false
  try:
    let checked = checkResultFromJson(proof["check_result"])
    $checked.treeRef == "tree-sha256-" & row["tree_hash"].getStr and
      oracleObservationMatches(row, checked)
  except CatchableError: false

proc transactionalOracleProofMatches(row: JsonNode): bool =
  let proof = row{"transactional_delivery_oracle"}
  if proof{"schema"}.getStr != DeliveryCommitOracleSchema or
      proof{"ok"} != %true or proof{"status"}.getStr != "passed" or
      row{"transactional_delivery_phase"}.getStr != "completed" or
      proof{"project_id"} != row{"project_id"} or
      proof{"plan_version"}.getInt <= 0 or
      proof{"plan_version"} != row{"pre_delivery_oracle","plan_version"} or
      proof{"root"}.getStr != row["case_root"].getStr / "cwd" or
      proof{"candidate_tree_hash"} != row{"tree_hash"} or
      proof{"tree_hash"}.getStr.len == 0 or proof{"tree_hash"} != row{"destination","tree_hash"} or
      proof{"destination_files"}.isNil or proof["destination_files"].kind != JArray or
      proof["destination_files"] != row{"destination_files"} or
      proof{"oracle_sha256"} != row{"pre_delivery_oracle_binding","oracle_sha256"}:
    return false
  let persisted = row{"persisted_progress","plan_version"}
  if not persisted.isNil and persisted != proof["plan_version"]: return false
  try:
    let checked = checkResultFromJson(proof["check_result"])
    $checked.treeRef == "tree-sha256-" & proof["tree_hash"].getStr and
      oracleObservationMatches(row, checked)
  except CatchableError: false

proc recheckQualifiedEvidence(state: JsonNode): bool =
  ## Later cases must not invalidate earlier evidence before the final verdict.
  ## Once invalidated, a campaign remains blocked and never replays those cases.
  result = not state{"evidence_invalid"}.getBool
  for row in state["cases"]:
    if row["status"].getStr != "qualified": continue
    var unchanged = false
    try:
      unchanged = destinationUnchanged(row) and
        treeFingerprint(row["accepted_tree"].getStr) == row["tree_hash"].getStr and
        proofFiles(row["accepted_tree"].getStr) == row["tree_files"] and
        proofFiles(row["case_root"].getStr / "trace") == row["trace_files"] and
        proofFiles(row["case_root"].getStr / "oracle-observations") == row["oracle_files"] and
        (not row{"pre_delivery_oracle_required"}.getBool or preDeliveryProofMatches(row)) and
        (not row{"transactional_delivery_oracle_required"}.getBool or transactionalOracleProofMatches(row))
    except CatchableError: discard
    if not unchanged:
      row["status"] = %"failed"
      row["qualified"] = %false
      row["reason"] = %"completed_campaign_evidence_changed_no_replay"
      result = false
  if not result:
    state["evidence_invalid"] = %true
    state["status"] = %"blocked"
    state["ok"] = %false
    for target in state["targets"]:
      for row in state["cases"]:
        if row["target_id"] == target["id"] and row["phase"].getStr == "prequal" and
            not row["qualified"].getBool:
          target["prequalification"] = %"not_passed"

proc prequalified(state: JsonNode; target: CampaignTarget; coderMode = ""; delivery = false;
                  track = ""; verifierRepair = false; preDeliveryOracle = false;
                  transactionalDeliveryOracle = false): bool =
  var count = 0
  for row in state["cases"]:
    if row["target_id"].getStr == target.id and row["phase"].getStr == "prequal":
      if track.len > 0 and row{"track"}.getStr("end_to_end") != track: continue
      if coderMode.len > 0 and (row["coder_mode"].getStr != coderMode or
          row{"verify_delivery"}.getBool != delivery or
          row{"verifier_repair_authorized"}.getBool != verifierRepair or
          row{"pre_delivery_oracle_required"}.getBool != preDeliveryOracle or
          row{"transactional_delivery_oracle_required"}.getBool != transactionalDeliveryOracle): continue
      inc count
      if not row{"qualified"}.getBool or
          row["configuration_fingerprint"].getStr != campaignTargetFingerprint(target): return false
  count > 0

proc prepareDestination(prepared: PreparedCampaign; scenario: CampaignScenario;
                        row: JsonNode; root: string) =
  let info = prepared.inputs["scenarios"][scenario.id]
  if seedFiles(root) != info["seed_files"]: fail("destination seed mismatch")
  commitCampaignSeed(root)
  row["protected_files"] = newJArray()
  if info.hasKey("local_edits"):
    let source = prepared.root / "inputs" / ("edits-" & scenario.id)
    for item in info["local_edits"]["files"]:
      let rel = item["path"].getStr
      let path = root / rel
      requireNoSymlinkPath(path)
      # Only replace the freshly copied baseline inside our private sandbox.
      if fileExists(path): removeFile(path)
      copyExact(source / rel, path, item["sha256"].getStr, item["executable"].getBool)
      row["protected_files"].add(item)
  row["initial_git"] = gitEvidence(root)
  row["initial_files"] = seedFiles(root)

proc runPreDeliveryOracle(prepared: PreparedCampaign; scenario: CampaignScenario;
                          row: JsonNode; doc: ProjectDoc): JsonNode =
  ## Host-only check on a private copy. The oracle body and observation are
  ## not supplied to any model, plan or repair prompt.
  result = %*{"schema":"nimfactory.delivery-preflight/0.1","ok":false,
    "status":"integrity_refused","reason":"candidate_identity",
    "project_id":doc.projectId,"plan_version":doc.currentPlanVersion,
    "tree_hash":doc.acceptedTreeHash,
    "oracle_sha256":prepared.inputs["scenarios"][scenario.id]["oracle"]["sha256"]}
  let root = row["case_root"].getStr
  let source = doc.acceptedTreeRef
  let dest = root / "cwd"
  if not row{"pre_delivery_oracle_required"}.getBool or
      doc.projectId != row["project_id"].getStr or doc.currentPlanVersion <= 0 or
      source.len == 0 or not dirExists(source) or
      not isPathInsideOrEqual(source, root) or source == root or
      isPathInsideOrEqual(source, dest) or isPathInsideOrEqual(dest, source):
    return
  var scratch = ""
  try:
    requireNoSymlinkPath(source)
    requireNoSymlinkPath(dest)
    if doc.acceptedTreeHash.len == 0 or treeFingerprint(source) != doc.acceptedTreeHash: return
    let before = proofFiles(source)
    result["source_files"] = before
    if gitEvidence(dest) != row["initial_git"] or proofFiles(dest) != row["initial_files"]:
      result["reason"] = %"destination_changed"
      return
    materializeInputs(prepared)
    scratch = createTempDir("nf-oracle-preflight-", "", root)
    privateDir(scratch)
    for item in before:
      let rel = item["path"].getStr
      copyExact(source / rel, scratch / rel, item["sha256"].getStr, item["executable"].getBool)
    if proofFiles(scratch) != before or treeFingerprint(scratch) != doc.acceptedTreeHash or
        proofFiles(source) != before or treeFingerprint(source) != doc.acceptedTreeHash: return
    let observationRoot = root / "oracle-observations"
    privateDir(observationRoot)
    let artifacts = newDirectoryArtifactStore(observationRoot)
    let runner = newCheckRunner(artifacts)
    let spec = frozenOracle(prepared, scenario)
    if row{"pre_delivery_oracle_binding","check_id"}.getStr != $spec.checkId or
        row{"pre_delivery_oracle_binding","oracle_sha256"} != result["oracle_sha256"]:
      result["reason"] = %"proof_invalid"
      return
    let checked = runner.runCheck(spec, scratch, treeIdForDir(scratch))
    result["check_result"] = checkResultToJson(checked)
    row["oracle_files"] = proofFiles(observationRoot)
    materializeInputs(prepared)
    if proofFiles(scratch) != before or proofFiles(source) != before or
        treeFingerprint(scratch) != doc.acceptedTreeHash or treeFingerprint(source) != doc.acceptedTreeHash:
      result["reason"] = %"tree_changed"
      return
    if gitEvidence(dest) != row["initial_git"] or proofFiles(dest) != row["initial_files"]:
      result["reason"] = %"destination_changed"
      return
    if checked.kind != ckOracle or checked.checkId != spec.checkId or
        checked.treeRef != treeId("tree-sha256-" & doc.acceptedTreeHash) or
        ($checked.observation).len == 0 or
        $checked.observation != "art-sha256-" & sha256Hex(artifacts.read(checked.observation)):
      result["reason"] = %"proof_invalid"
      return
    result["ok"] = %(checked.status == csExecuted and checked.outcome == coPass)
    result["status"] = %(if result["ok"].getBool: "passed" else: "refused")
    result["reason"] = %(if result["ok"].getBool: "oracle_pass" else: "oracle_refused")
  except CatchableError:
    result["ok"] = %false
    result["status"] = %"integrity_refused"
    result["reason"] = %"preflight_exception"
  finally:
    if scratch.len > 0 and dirExists(scratch):
      try: removeDir(scratch)
      except CatchableError: discard

proc runTransactionalOracle(prepared: PreparedCampaign; scenario: CampaignScenario;
                            row: JsonNode; doc: ProjectDoc; dest: string): JsonNode =
  ## The managed delta is applied but not staged or committed. This is the
  ## actual destination, not a second candidate copy. Never ask a model to
  ## resolve the result or hide a mutation from the compensation journal.
  result = %*{"schema":DeliveryCommitOracleSchema,"ok":false,
    "status":"integrity_refused","reason":"destination_identity","root":dest,
    "project_id":doc.projectId,"plan_version":doc.currentPlanVersion,
    "candidate_tree_hash":doc.acceptedTreeHash,
    "oracle_sha256":prepared.inputs["scenarios"][scenario.id]["oracle"]["sha256"]}
  let root = row["case_root"].getStr
  let source = doc.acceptedTreeRef
  if not row{"transactional_delivery_oracle_required"}.getBool or
      doc.projectId != row["project_id"].getStr or doc.currentPlanVersion <= 0 or
      dest != root / "cwd" or dest != doc.cwd or
      source.len == 0 or not dirExists(source) or not isPathInsideOrEqual(source, root) or
      source == root or isPathInsideOrEqual(source, dest) or isPathInsideOrEqual(dest, source):
    return
  try:
    requireNoSymlinkPath(source)
    requireNoSymlinkPath(dest)
    if doc.acceptedTreeHash.len == 0 or treeFingerprint(source) != doc.acceptedTreeHash: return
    let sourceFiles = proofFiles(source)
    let candidateRow = row.copy()
    candidateRow["tree_hash"] = %doc.acceptedTreeHash
    candidateRow["tree_files"] = sourceFiles
    if not preDeliveryProofMatches(candidateRow) or
        candidateRow{"pre_delivery_oracle","plan_version"}.getInt != doc.currentPlanVersion:
      result["reason"] = %"proof_invalid"
      return
    let before = proofFiles(dest)
    let beforeGit = gitEvidence(dest)
    result["destination_files"] = before
    result["tree_hash"] = beforeGit["tree_hash"]
    if beforeGit{"head"} != row{"initial_git","head"} or
        beforeGit{"branch"} != row{"initial_git","branch"}:
      return
    for protected in row["protected_files"]:
      var found = false
      for item in before:
        if item == protected: found = true
      if not found: return
    materializeInputs(prepared)
    let observationRoot = root / "oracle-observations"
    privateDir(observationRoot)
    let artifacts = newDirectoryArtifactStore(observationRoot)
    let runner = newCheckRunner(artifacts)
    let spec = frozenOracle(prepared, scenario)
    if row{"pre_delivery_oracle_binding","check_id"}.getStr != $spec.checkId or
        row{"pre_delivery_oracle_binding","oracle_sha256"} != result["oracle_sha256"]:
      result["reason"] = %"proof_invalid"
      return
    let checked = runner.runCheck(spec, dest, treeIdForDir(dest))
    result["check_result"] = checkResultToJson(checked)
    row["oracle_files"] = proofFiles(observationRoot)
    materializeInputs(prepared)
    if proofFiles(dest) != before or gitEvidence(dest) != beforeGit or
        proofFiles(source) != sourceFiles or treeFingerprint(source) != doc.acceptedTreeHash:
      result["reason"] = %"destination_changed"
      return
    if checked.kind != ckOracle or checked.checkId != spec.checkId or
        $checked.treeRef != "tree-sha256-" & result["tree_hash"].getStr or
        ($checked.observation).len == 0 or
        $checked.observation != "art-sha256-" & sha256Hex(artifacts.read(checked.observation)):
      result["reason"] = %"proof_invalid"
      return
    if checked.status == csExecuted and checked.outcome == coPass and
        not oracleObservationMatches(row, checked):
      result["reason"] = %"proof_invalid"
      return
    result["ok"] = %(checked.status == csExecuted and checked.outcome == coPass)
    result["status"] = %(if result["ok"].getBool: "passed" else: "refused")
    result["reason"] = %(if result["ok"].getBool: "oracle_pass" else: "oracle_refused")
  except CatchableError:
    result["ok"] = %false
    result["status"] = %"integrity_refused"
    result["reason"] = %"transactional_oracle_exception"

proc executeScenario(session: CampaignSession; scenario: CampaignScenario;
                     req: ProjectRequest; row: JsonNode): ProjectReport =
  let root = row["case_root"].getStr
  row["commands"] = newJArray()
  proc issue(kind: string; version = -1): ProjectReport =
    let commandId = if kind == RunCommand: req.commandId else: req.commandId & "-" & kind
    let payload = %*{"cwd": req.cwd, "artifact_dir": req.artifactDir,
      "worktree": req.worktree, "route": "api", "coder_mode": scenario.coderMode,
      "max_steps": (if kind == ResumeCommand: scenario.maxSteps - 1 else: scenario.maxSteps),
      "max_agent_iterations": scenario.maxAgentIterations,
      "delivery_policy": (if scenario.verifyDelivery: "deliver_local_on_success" else: "build_and_verify")}
    if kind == RunCommand and scenario.verifierRepair:
      payload["explicit_authorization"] = %VerifierRepairAuthorization
    case kind
    of RunCommand, AskPlanCommand: payload["objective"] = %scenario.objective
    of RevisePlanCommand: payload["refinement"] = %scenario.amendment
    of ResumeCommand: payload["execute"] = %true
    else: discard
    let env = CommandEnvelope(schema: CommandEnvelopeSchema, kind: kind, commandId: commandId,
      projectId: req.projectId, payload: payload, hasExpectedPlanVersion: version >= 0,
      expectedPlanVersion: max(version, 0))
    let suffix = if kind == RunCommand: "" else: "-" & kind
    writeProjection(root / ("command" & suffix & ".json"), commandEnvelopeToJson(env))
    result = project_command.executeCommand(session.store, env, req)
    if kind != RunCommand: writeProjection(root / ("project" & suffix & ".json"), result.report)
    var compileRepairs, localRepairs, revisions, planFormatRepairs, briefGapRepairs = 0
    var planRejections = newJArray()
    var caseDiagnostics = newJArray()
    var interventionEvidence = newJArray()
    let actions = result.report{"interventions"}.getElems
    for action in actions:
      let actionKind = action{"kind"}.getStr
      var evidence = %*{"kind": (if actionKind.startsWith("step:"): "step" else: actionKind),
        "verdict": action{"verdict"}, "ok": action{"ok"}}
      if action{"diagnostic"}.len > 0:
        evidence["diagnostic"] = action["diagnostic"]
      if actionKind == "repair:deterministic":
        # Host intervention, not an inference about repair from final delivery.
        evidence["provider_calls"] = action{"provider_calls"}
      if action{"observed_challenge"}.getStr in ["local","revision"]:
        evidence["observed_challenge"] = action["observed_challenge"]
        row["observed_challenge"] = action["observed_challenge"]
      interventionEvidence.add(evidence)
      if action{"compile_repair_attempted"}.getBool: inc compileRepairs
      if action{"local_repair_attempted"}.getBool: inc localRepairs
      if actionKind == "revise:auto": inc revisions
      if action{"plan_format_repair_attempted"}.getBool: inc planFormatRepairs
      if action{"brief_gap_repair_attempted"}.getBool: inc briefGapRepairs
      let rejection = action{"initial_plan_rejection"}.getStr
      if rejection.len > 0: planRejections.add(%rejection)
      let diagnostic = action{"command_case_diagnostic"}
      if diagnostic{"initial"}.getStr.len > 0 or diagnostic{"last_observed"}.getStr.len > 0:
        caseDiagnostics.add(diagnostic.copy())
    # Standalone ask/revise commands don't have run's intervention list.
    if actions.len == 0:
      let receipt = result.report{"plan_result_admission"}
      if result.planFormatRepairAttempted or
          receipt{"format_repair_attempted"}.getBool: inc planFormatRepairs
      if result.briefGapRepairAttempted or
          receipt{"brief_gap_repair_attempted"}.getBool: inc briefGapRepairs
      let rejection = if result.initialPlanRejection.len > 0: result.initialPlanRejection
        else: receipt{"initial_plan_rejection"}.getStr
      if rejection.len > 0: planRejections.add(%rejection)
      let diagnostic = receipt{"command_case_diagnostic"}
      if diagnostic{"initial"}.getStr.len > 0 or diagnostic{"last_observed"}.getStr.len > 0:
        caseDiagnostics.add(diagnostic.copy())
    let command = %*{"kind": kind, "command_id": commandId, "ok": result.ok,
      "verdict": result.verdict, "plan_version": result.doc.currentPlanVersion,
      "compile_repairs": compileRepairs, "local_repairs": localRepairs, "auto_revisions": revisions,
      "plan_format_repairs": planFormatRepairs, "brief_gap_repairs": briefGapRepairs,
      "plan_rejections": planRejections,
      "command_case_diagnostics": caseDiagnostics, "interventions":interventionEvidence}
    if actions.len == 0:
      let diagnostic = interventionDiagnostic(result)
      if diagnostic.len > 0: command["diagnostic"] = diagnostic
    let admission = result.report{"verifier_repair_admission"}
    if admission{"schema"}.getStr == "nimfactory.verifier-repair-admission/0.1":
      command["verifier_repair_admission"] = admission.copy()
    # Keep the terminal step's own receipt. A campaign-wide send total does
    # not indicate whether this particular candidate reached the agent.
    let recovery = result.report{"apply", "native_recovery"}
    if recovery{"schema"}.getStr == "nimfactory.native-recovery/0.1":
      command["native_recovery"] = %*{"code": recovery{"code"}, "action": recovery{"action"},
        "reason": recovery{"reason"}, "effect_status": recovery{"effect_status"},
        "broker_sends": recovery{"broker_sends"}}
    row["commands"].add(command)
  if scenario.amendment.len == 0: return issue(RunCommand)
  result = issue(AskPlanCommand)
  if not result.ok or result.doc.currentPlanVersion <= 0: return
  let initial = result.doc.currentPlanVersion
  result = issue(RevisePlanCommand, initial)
  if not result.ok or result.doc.currentPlanVersion <= initial: return
  result = issue(PauseAfterStepCommand, result.doc.currentPlanVersion)
  if not result.ok or result.verdict != "paused_after_step" or not result.doc.paused or
      result.report{"paused_after_step"}.getStr.len == 0: return
  result = issue(ResumeCommand, result.doc.currentPlanVersion)

proc verifyScenario(prepared: PreparedCampaign; scenario: CampaignScenario;
                    row: JsonNode; outcome: ProjectReport): bool =
  let tree = outcome.doc.acceptedTreeRef
  let root = row["case_root"].getStr
  row["oracle_status"] = %"not_executed"
  row["destination_delivered"] = %false
  row["verification_scope"] = %"none"
  if scenario.transactionalDeliveryOracle:
    let effect = outcome.doc.deliveryEffect
    if effect{"transactional_oracle_required"}.getBool:
      row["transactional_delivery_phase"] = effect{"phase"}
      let gate = effect{"transactional_oracle"}
      if not gate.isNil: row["transactional_delivery_oracle"] = gate.copy()
    if deliveryRecoveryRequired(outcome.doc) or outcome.verdict == "delivery_uncertain":
      row["transactional_delivery_uncertain"] = %true
  if scenario.preDeliveryOracle:
    let proof = outcome.report{"materialization","pre_delivery_oracle"}
    if not proof.isNil:
      row["pre_delivery_oracle"] = proof.copy()
      if proof{"ok"} != %true:
        if tree.len > 0 and dirExists(tree) and treeFingerprint(tree) == outcome.doc.acceptedTreeHash:
          row["tree_files"] = proofFiles(tree)
        row["reason"] = %(if proof{"status"}.getStr == "refused": "pre_delivery_oracle_failed"
                          else: "pre_delivery_oracle_integrity")
        let cwd = root / "cwd"
        requireNoSymlinkPath(cwd)
        row["observed_git"] = gitEvidence(cwd)
        row["owner_work_preserved"] = %(row["observed_git"] == row["initial_git"] and
          proofFiles(cwd) == row["initial_files"])
        return false
  if scenario.transactionalDeliveryOracle:
    let gate = row{"transactional_delivery_oracle"}
    if not gate.isNil and gate{"ok"} != %true:
      if tree.len > 0 and dirExists(tree) and treeFingerprint(tree) == outcome.doc.acceptedTreeHash:
        row["tree_files"] = proofFiles(tree)
      let cwd = root / "cwd"
      requireNoSymlinkPath(cwd)
      row["observed_git"] = gitEvidence(cwd)
      let preserved = row["observed_git"] == row["initial_git"] and proofFiles(cwd) == row["initial_files"]
      row["owner_work_preserved"] = %preserved
      # Compensation is only a fact if the durable effect and the independent
      # full destination inventory both attest it. Otherwise stop globally.
      if not preserved or row{"transactional_delivery_phase"}.getStr != "compensated" or
          row{"transactional_delivery_uncertain"}.getBool or outcome.ok:
        row["transactional_delivery_uncertain"] = %true
        row["reason"] = %"transactional_delivery_uncertain"
      else:
        row["reason"] = %(if gate{"status"}.getStr == "refused":
          "transactional_oracle_failed" else: "transactional_oracle_integrity")
      return false
  if scenario.recovery.supplied and outcome.ok:
    let command = row["commands"][0]
    let requested = scenario.recovery.challenge
    let attempts = if requested == "local": command{"local_repairs"}.getInt
                   else: command{"auto_revisions"}.getInt
    if row{"observed_challenge"}.getStr != requested or attempts < 1 or
        row{"trace","physical_exchanges"}.getInt < 1:
      row["reason"] = %"recovery_not_exercised"
      return false
  if not outcome.ok or outcome.verdict notin ["done", "delivered_local"] or
      (scenario.amendment.len > 0 and (row["commands"].len != 4 or outcome.doc.paused)):
    row["reason"] = %("engine:" & outcome.verdict)
    if scenario.verifyDelivery:
      let cwd = root / "cwd"
      requireNoSymlinkPath(cwd)
      row["observed_git"] = gitEvidence(cwd)
      row["owner_work_preserved"] = %(row["observed_git"] == row["initial_git"] and
        proofFiles(cwd) == row["initial_files"])
    return false
  if tree.len == 0 or treeFingerprint(tree) != outcome.doc.acceptedTreeHash:
    row["reason"] = %"invalid_candidate_evidence"
    return false
  row["tree_files"] = proofFiles(tree)
  var subject = tree
  if scenario.verifyDelivery:
    subject = root / "cwd"
    requireNoSymlinkPath(subject)
    if not attestDestination(row, proofFiles(subject), outcome):
      row["reason"] = %"delivery_or_owner_state_unverified"
      return false
    row["destination_delivered"] = %true
    row["owner_work_preserved"] = %true
  row["verification_scope"] = %(if scenario.verifyDelivery: "delivered_destination"
                                else: "accepted_immutable_tree")
  if scenario.preDeliveryOracle and (not preDeliveryProofMatches(row) or
      row{"pre_delivery_oracle","plan_version"}.getInt != outcome.doc.currentPlanVersion):
    row["reason"] = %"pre_delivery_oracle_integrity"
    return false
  if scenario.transactionalDeliveryOracle and not transactionalOracleProofMatches(row):
    row["reason"] = %"transactional_oracle_integrity"
    return false
  # Freeze/check the oracle *again* after builder execution, before launching it.
  materializeInputs(prepared)
  let runner = newCheckRunner(newDirectoryArtifactStore(root / "oracle-observations"))
  let checked = runner.runCheck(frozenOracle(prepared, scenario), subject, treeIdForDir(subject))
  row["oracle"] = checkResultToJson(checked)
  row["oracle_status"] = %($checked.status)
  row["oracle_files"] = proofFiles(root / "oracle-observations")
  if not destinationUnchanged(row) or treeFingerprint(tree) != outcome.doc.acceptedTreeHash or
      row["tree_files"] != proofFiles(tree) or
      (scenario.preDeliveryOracle and not preDeliveryProofMatches(row)) or
      (scenario.transactionalDeliveryOracle and not transactionalOracleProofMatches(row)):
    row["reason"] = %"verification_evidence_changed"
    row["destination_delivered"] = %false
    if scenario.verifyDelivery: row["owner_work_preserved"] = newJNull()
    if scenario.transactionalDeliveryOracle:
      row["transactional_delivery_uncertain"] = %true
  elif checked.status != csExecuted or checked.outcome != coPass:
    row["reason"] = %"independent_oracle_failed"
  else:
    return true

proc caseMetrics(row: JsonNode): JsonNode =
  let trace = row{"trace"}
  var compileRepairs, localRepairs, revisions, planFormatRepairs, briefGapRepairs = 0
  for command in row{"commands"}.getElems:
    compileRepairs += command["compile_repairs"].getInt
    localRepairs += command["local_repairs"].getInt
    revisions += command["auto_revisions"].getInt
    planFormatRepairs += command{"plan_format_repairs"}.getInt
    briefGapRepairs += command{"brief_gap_repairs"}.getInt
  result = %*{"elapsed_ms": row["elapsed_ms"], "human_assists": 0,
    "compile_repairs": compileRepairs, "local_repairs": localRepairs, "auto_revisions": revisions,
    "plan_format_repairs": planFormatRepairs, "brief_gap_repairs": briefGapRepairs,
    "physical_exchanges": nil, "input_tokens": nil, "output_tokens": nil, "cost_microusd": nil}
  result["broker_attempts"] = %row{"invocations"}.len
  if row{"status"}.getStr == "unknown":
    for key in ["compile_repairs", "local_repairs", "auto_revisions", "plan_format_repairs", "brief_gap_repairs"]: result[key] = newJNull()
  elif not trace{"complete"}.getBool and row{"invocations"}.len > 0:
    # Only explicit pre-send refusals establish zero. A missing capture never does.
    var allRefused = true
    for invocation in row["invocations"]:
      if invocation{"sent"} != %false or invocation{"outcome"}.getStr != "refused_before_send":
        allRefused = false
    if allRefused:
      for key in ["physical_exchanges", "input_tokens", "output_tokens"]: result[key] = %0
      result["cost_microusd"] = %"0"
  if trace{"complete"}.getBool:
    for key in ["physical_exchanges", "input_tokens", "output_tokens"]: result[key] = trace[key]
    var cost = 0'i64
    for invocation in row["invocations"]:
      let amount = parseBiggestInt(invocation["cost_microusd"].getStr)
      if amount > int64.high - cost: return
      cost += amount
    result["cost_microusd"] = %($cost)

proc runCampaign*(manifestPath, rootDir: string; authorizeCandidate = "";
                  allowPaid = false): JsonNode =
  let prepared = prepareInputs(manifestPath, rootDir)
  if authorizeCandidate != CampaignSourceSha: fail("run requires explicit authorization for this candidate SHA")
  if not CampaignBuildClean: fail("campaign binary was compiled from a dirty source tree")
  for target in prepared.spec.targets:
    if not target.localOnly and not allowPaid:
      fail("nonlocal campaign target requires explicit --allow-paid authorization")
  let expected = initialState(prepared)
  let session = openCampaignSession(prepared.root, prepared.identity, expected)
  defer: closeCampaignSession(session)
  validateSchedule(session.state, expected)
  materializeInputs(prepared)
  var state = session.state.copy()
  # This counter describes prepare only. Invocation and physical exchange
  # counts in an execution report come from that execution's receipts.
  if state.hasKey("inference_calls_this_command"):
    state.delete("inference_calls_this_command")
  let blockers = admission(prepared)
  state["admission_blockers"] = blockers
  var interrupted = false
  for row in state["cases"]:
    if row["status"].getStr in ["started", "unknown"]:
      row["status"] = %"unknown"
      row["qualified"] = %false
      row["reason"] = %"interrupted_or_unknown_attempt_no_automatic_replay"
      interrupted = true
  if interrupted:
    state["status"] = %"unknown"
    state["ok"] = %false
    state["budget_observation"] = %"last_persisted_checkpoint_not_a_final_invoice"
    save(session, state)
    return state
  if state.hasKey("budget_checkpoint"):
    try:
      if ledgerCheckpoint(session.root) != state["budget_checkpoint"]:
        fail("campaign ledger changed since the persisted checkpoint")
    except CatchableError as e:
      state["status"] = %"blocked"
      state["ok"] = %false
      state["budget_integrity_error"] = %e.msg
      save(session, state)
      return state
  requireNoSymlinkPath(session.root / "budget.ledger")
  let ledger = openFileBudgetLedger(session.root / "budget")
  defer: closeFileBudgetLedger(ledger)
  ledger.defineScope("default", prepared.spec.ceilingMicroUsd, prepared.spec.maxSends, onlyIfMissing = true)
  for row in ledger.snapshot()["scopes"]:
    if row["scope"].getStr == "default" and
        (row["ceiling_microusd"].getStr != prepared.spec.ceilingMicroUsd or
         row["max_sends"].getInt != prepared.spec.maxSends): fail("campaign budget ceiling differs")
  for i, allocation in prepared.spec.series:
    let scope = projectScope("", i+1)
    ledger.defineScope(scope, allocation.ceilingMicroUsd, allocation.maxSends, onlyIfMissing=true)
    let actual = campaignBudgetScope(ledger.snapshot(), scope)
    if actual{"ceiling_microusd"}.getStr != allocation.ceilingMicroUsd or
        actual{"max_sends"}.getInt != allocation.maxSends: fail("campaign series budget differs")
  if unresolved(ledger.snapshot()):
    state["status"] = %"unknown"
    state["ok"] = %false
    observeBudget(state, ledger)
    save(session, state)
    return state
  let gitEnv = isolateGit()
  defer: restoreGit(gitEnv)
  if not recheckQualifiedEvidence(state):
    save(session, state)
    return state
  if blockers.len > 0:
    state["status"] = %"blocked"
    state["ok"] = %false
    observeBudget(state, ledger)
    save(session, state)
    return state
  let originalBroker = getDefaultBroker()
  if originalBroker.isNil: fail("campaign requires the composed product broker")
  defer: registerDefaultBroker(originalBroker)
  let width = prepared.spec.scenarios.len
  var stopped = newSeq[string](width)
  var stoppedTargets = initTable[(int, string), string]()
  let quarantined = newJArray()  # in-process only; any later invocation stops on unknown
  var interruptedSeries = false
  for index in campaignSchedule(prepared.spec):
    let target = prepared.spec.targets[index div width]
    let scenario = prepared.spec.scenarios[index mod width]
    let phase = scenario.phase
    let row = state["cases"][index]
    if row["status"].getStr != "not_run": continue
    let track = if scenario.recovery.supplied: "recovery" else: "end_to_end"
    let series = row{"series"}.getInt
    let scope = if series > 0: projectScope("", series) else: ""
    let caseScope = if prepared.spec.isolateTargets:
        projectScope(row["project_id"].getStr, series) else: ""
    let activeScope = if caseScope.len > 0: caseScope else: scope
    let targetKey = (series, row{"transport_target_fingerprint"}.getStr)
    if series > 0:
      let allocation = campaignBudgetScope(ledger.snapshot(), scope)
      if stopped[series-1].len == 0 and
          allocation["sends_spent"].getInt + allocation["sends_reserved"].getInt >= allocation["max_sends"].getInt:
        stopped[series-1] = "series_budget_exhausted"
      if stopped[series-1].len > 0:
        row["status"] = %"blocked"
        row["reason"] = %stopped[series-1]
        if prepared.spec.isolateTargets: row["series_stop_scope"] = %"series"
        save(session, state)
        continue
      if prepared.spec.isolateTargets and targetKey in stoppedTargets:
        row["status"] = %"blocked"
        row["reason"] = %stoppedTargets[targetKey]
        row["series_stop_scope"] = %"effective_target"
        save(session, state)
        continue
    # In a sealed series the matching agent mode has its own independent gate.
    if phase == "main" and ((series == 0 and not prequalified(state, target, track=track)) or
        not prequalified(state, target, scenario.coderMode, scenario.verifyDelivery, track,
          verifierRepair = scenario.verifierRepair, preDeliveryOracle = scenario.preDeliveryOracle,
          transactionalDeliveryOracle = scenario.transactionalDeliveryOracle)):
      row["status"] = %"blocked"
      row["reason"] = %"configuration_prequalification_not_passed"
      save(session, state)
      continue
    if unresolved(ledger.snapshot(), activeScope, quarantined):
      state["status"] = %"unknown"
      state["ok"] = %false
      observeBudget(state, ledger)
      save(session, state)
      return state
    materializeInputs(prepared)
    let caseRoot = session.root / "cases" / row["id"].getStr
    if dirExists(caseRoot): fail("unstarted case directory already exists; inspect before retry")
    for sub in ["cwd", "artifacts", "worktrees", "trace"]: privateDir(caseRoot / sub)
    let seed = session.root / "inputs" / ("seed-" & scenario.id)
    for file in prepared.inputs["scenarios"][scenario.id]["seed_files"]:
      copyExact(seed / file["path"].getStr, caseRoot / "cwd" / file["path"].getStr,
        file["sha256"].getStr, file["executable"].getBool)
    row["case_root"] = %caseRoot
    row["status"] = %"started"
    row["started_at"] = %nowUtc()
    state["status"] = %"running"
    state["ok"] = %false
    observeBudget(state, ledger)
    row["budget_before"] = campaignBudgetScope(state["budget"])
    if series > 0: row["series_budget_before"] = campaignBudgetScope(state["budget"], scope)
    save(session, state)
    let savedEnv = enterEnvironment(target, prepared, caseRoot / "trace")
    let guard = newCampaignBroker(originalBroker, ledger, targetBinding(target),
      prepared.spec.mode == "strict", target.boundedGenerationLimits, scope, quarantined,
      caseScope = caseScope)
    registerDefaultBroker(guard)
    let started = epochTime()
    var stage = "setup"
    try:
      var req = defaultProjectRequest()
      req.storePath = session.root / "state.sqlite"
      req.projectId = row["project_id"].getStr
      req.commandId = row["command_id"].getStr
      req.repairInput = scenario.recovery
      req.cwd = caseRoot / "cwd"
      req.artifactDir = caseRoot / "artifacts"
      req.worktree = caseRoot / "worktrees"
      req.budgetLedger = ledger
      req.budgetSeries = series
      req.agentBuilder = newDefaultAgentBuilder(guard, req.cwd)
      req = withRequestCheckPorts(req)
      if scenario.verifyDelivery:
        prepareDestination(prepared, scenario, row, req.cwd)
      if scenario.preDeliveryOracle:
        # Capture immutable values for the synchronous command. A duplicate
        # invocation is not a new authorization for an oracle run.
        let gateScenario = scenario
        let gateRow = row
        var gateInvoked = false
        req.deliveryPreflight = proc(doc: ProjectDoc): JsonNode =
          if gateInvoked: return %*{"schema":"nimfactory.delivery-preflight/0.1",
            "ok":false,"status":"integrity_refused","reason":"duplicate_preflight",
            "project_id":doc.projectId,"plan_version":doc.currentPlanVersion,"tree_hash":doc.acceptedTreeHash}
          gateInvoked = true
          result = runPreDeliveryOracle(prepared, gateScenario, gateRow, doc)
          if gateScenario.transactionalDeliveryOracle:
            gateRow["pre_delivery_oracle"] = result.copy()
      if scenario.transactionalDeliveryOracle:
        let commitScenario = scenario
        let commitRow = row
        var commitInvoked = false
        let verifyCommit = proc(doc: ProjectDoc; dest: string): JsonNode =
          if commitInvoked:
            return %*{"schema":DeliveryCommitOracleSchema,"ok":false,
              "status":"integrity_refused","reason":"duplicate_commit_oracle"}
          commitInvoked = true
          runTransactionalOracle(prepared, commitScenario, commitRow, doc, dest)
        let verifyCompensation = proc(dest: string): bool =
          try:
            dest == commitRow["case_root"].getStr / "cwd" and
              gitEvidence(dest) == commitRow["initial_git"] and
              proofFiles(dest) == commitRow["initial_files"]
          except CatchableError: false
        req.deliveryCommitGate = DeliveryCommitGate(
          verify: verifyCommit, compensated: verifyCompensation)
      stage = "engine"
      let outcome = executeScenario(session, scenario, req, row)
      row["engine_ok"] = %outcome.ok
      row["engine_verdict"] = %outcome.verdict
      stage = "receipt"
      writeProjection(caseRoot / "project.json", outcome.report)
      row["invocations"] = guard.receipts()
      row["trace"] = traceEvidence(caseRoot / "trace", row["invocations"], target)
      row["trace_files"] = proofFiles(caseRoot / "trace")
      row["accepted_tree"] = %outcome.doc.acceptedTreeRef
      row["tree_hash"] = %outcome.doc.acceptedTreeHash
      stage = "verification"
      let verified = verifyScenario(prepared, scenario, row, outcome)
      stage = "evidence"
      # A verifier is allowed no mutation of the committed evidence inputs.
      materializeInputs(prepared)
      let indeterminate = guard.halted() or unresolved(ledger.snapshot(), activeScope, quarantined) or
        (scenario.transactionalDeliveryOracle and row{"transactional_delivery_uncertain"}.getBool)
      let qualified = verified and row["trace"]["complete"].getBool and not indeterminate
      row["qualified"] = %qualified
      row["status"] = %(if indeterminate: "unknown" elif qualified: "qualified" else: "failed")
      if not qualified and not row.hasKey("reason"):
        row["reason"] = %(if guard.halted(): guard.haltReason() else: "incomplete_exchange_evidence")
    except CatchableError as e:
      # Preserve typed failure without treating an exhausted budget as
      # proof that every effect of the enclosing engine command is known.
      row["status"] = %"unknown"
      row["qualified"] = %false
      row["reason"] = %e.msg
      if e of FactoryError:
        let failure = (ref FactoryError)(e)
        row["case_exception"] = %*{"stage": stage, "code": $failure.code, "phase": failure.phase}
      else:
        row["case_exception"] = %*{"stage": stage, "code": "unclassified"}
      row["invocations"] = guard.receipts()
      row["trace"] = traceEvidence(caseRoot / "trace", row["invocations"], target)
    finally:
      leaveEnvironment(savedEnv)
      registerDefaultBroker(originalBroker)
    row["elapsed_ms"] = %int64((epochTime() - started) * 1000)
    row["finished_at"] = %nowUtc()
    row["metrics"] = caseMetrics(row)
    observeBudget(state, ledger)
    row["budget_after"] = campaignBudgetScope(state["budget"])
    if series > 0: row["series_budget_after"] = campaignBudgetScope(state["budget"], scope)
    row["persisted_progress"] = persistedProgress(session, row["project_id"].getStr)
    row["budget_has_unresolved_reservations"] = %unresolved(state["budget"])
    for t in state["targets"]:
      if t["id"].getStr == target.id:
        t["prequalification"] = %(if prequalified(state, target): "passed" else: "not_passed")
    save(session, state)
    if row["status"].getStr == "unknown":
      state["status"] = %"unknown"
      state["ok"] = %false
      if series > 0 and isolateProviderFailure(row, state["budget"], quarantined,
          scope, activeScope, target, prepared.spec.isolateTargets):
        if prepared.spec.isolateTargets:
          stoppedTargets[targetKey] = "series_interrupted"
          row["series_stop_scope"] = %"effective_target"
        else:
          stopped[series-1] = "series_interrupted"
        row["series_stopped"] = %"series_interrupted"
        interruptedSeries = true
        save(session, state)
        continue
      if series > 0 and not row{"transactional_delivery_uncertain"}.getBool and
          row{"case_exception","code"}.getStr == "budget_exhausted" and
          row{"case_exception","phase"}.getStr == "budget" and not guard.halted() and
          not unresolved(state["budget"], activeScope, quarantined):
        # Exhaustion of a shared allocation stops the entire series, not just
        # one transport target; unknown reservations still consume its ceiling.
        stopped[series-1] = "series_budget_exhausted"
        row["series_stopped"] = %"series_budget_exhausted"
        if prepared.spec.isolateTargets: row["series_stop_scope"] = %"series"
        interruptedSeries = true
        save(session, state)
        continue
      save(session, state)
      return state
  if not recheckQualifiedEvidence(state):
    save(session, state)
    return state
  var allPassed = state["cases"].len > 0
  for row in state["cases"]:
    if not row["qualified"].getBool: allPassed = false
  state["ok"] = %allPassed
  state["status"] = %(if interruptedSeries: "unknown" else: "completed")
  observeBudget(state, ledger)
  save(session, state)
  state
