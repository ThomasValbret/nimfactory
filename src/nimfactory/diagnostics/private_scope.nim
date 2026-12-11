## Opt-in private diagnostic correlation for synchronous project activations.
## Neither an execution authority nor a second ledger. No model content here.
import std/[os, strutils, json, tempfiles]
import ../contracts/[ports, canonical, events]

const PrivateTraceEnv* = "NIMFACTORY_PRIVATE_TRACE_DIR"

type ProjectTraceScope* = object
  folder*: string
  previous*: string

var activeScope {.threadvar.}: string

proc traceEnabled*(): bool =
  getEnv(PrivateTraceEnv).strip().len > 0

proc privateTraceDir*(prefix: string): string =
  let root = getEnv(PrivateTraceEnv).strip()
  if root.len == 0: return ""
  if not root.isAbsolute or not dirExists(root) or symlinkExists(root):
    raise newException(IOError, "private trace root must be an existing absolute non-symlink directory")
  when defined(posix):
    if getFilePermissions(root) != {fpUserRead, fpUserWrite, fpUserExec}:
      raise newException(IOError, "private trace root must have permissions 0700")
  result = createTempDir(prefix, "", root)
  when defined(posix):
    setFilePermissions(result, {fpUserRead, fpUserWrite, fpUserExec})

proc writePrivate*(path, body: string) =
  # Atomic publication of complete JSON/metadata, private parent directory.
  # A crash can leave a temporary file; the offline auditor flags it.
  let tmp = path & ".tmp"
  writeFile(tmp, body)
  when defined(posix):
    setFilePermissions(tmp, {fpUserRead, fpUserWrite})
  moveFile(tmp, path)

proc currentTraceCorrelation*(): JsonNode =
  if activeScope.len == 0: return newJNull()
  parseJson(activeScope)

proc traceFileHash*(path: string): string =
  if fileExists(path): sha256Hex(readFile(path)) else: ""

proc writeTraceState*(body: string): string =
  ## Exact bytes written by the project transaction, retained privately.
  ## The SQLite event, not this file, determines whether the commit succeeded.
  let corr = currentTraceCorrelation()
  if corr.kind == JNull: return ""
  let id = corr{"trace_activation_id"}.getStr
  let folder = getEnv(PrivateTraceEnv).strip() / id
  if id.len == 0 or not dirExists(folder) or symlinkExists(folder):
    raise newException(IOError, "private project trace folder unavailable")
  result = sha256Hex(body)
  let path = folder / ("state-" & result & ".json")
  if fileExists(path):
    if symlinkExists(path) or traceFileHash(path) != result:
      raise newException(IOError, "private project state snapshot identity mismatch")
  else:
    writePrivate(path, body)

proc startProjectTrace*(projectId, commandId, operation: string;
                        key: ActivationKey; lease: Lease): ProjectTraceScope =
  result.previous = activeScope
  result.folder = privateTraceDir("project-")
  if result.folder.len == 0: return
  let corr = %*{"trace_activation_id":lastPathPart(result.folder),
    "parent_activation_id":currentTraceCorrelation(){"trace_activation_id"}.getStr,
    "project_id":projectId,"command_id":commandId,"operation":operation,
    "run_id":key.missionId,"plan_version":key.planVersion,"step_id":key.stepId,
    "branch":key.branch,"lease_attempt_id":lease.attemptId,"lease_epoch":lease.epoch}
  writePrivate(result.folder / "intent.json", $(%*{
    "schema":"nimfactory.private-project-intent/1.0","correlation":corr,
    "ts":utcIsoNow()}) & "\n")
  activeScope = $corr

proc finishProjectTrace*(scope: ProjectTraceScope; ok: bool; verdict: string;
                         providerCalls, apiCalls, planVersion: int;
                         acceptedHash, leaseOutcome: string) =
  activeScope = scope.previous
  if scope.folder.len == 0: return
  try:
    writePrivate(scope.folder / "completion.json", $(%*{
      "schema":"nimfactory.private-project-completion/1.0",
      "intent_sha256":traceFileHash(scope.folder / "intent.json"),
      "ts":utcIsoNow(),"ok":ok,"verdict":verdict,
      "provider_calls":providerCalls,"api_calls":apiCalls,
      "plan_version":planVersion,"accepted_tree_hash":acceptedHash,
      "lease_outcome":leaseOutcome}) & "\n")
  except CatchableError:
    stderr.writeLine("NimFactory: private project completion unavailable")

proc startPlannedTrace*(attemptId, role, profileId, budgetScope: string): string =
  result = privateTraceDir("planned-")
  if result.len == 0: return
  writePrivate(result / "intent.json", $(%*{
    "schema":"nimfactory.private-planned-intent/1.0",
    "factory_attempt_id":attemptId,"role":role,"profile_id":profileId,
    "budget_scope":budgetScope,"correlation":currentTraceCorrelation(),
    "ts":utcIsoNow()}) & "\n")

proc finishPlannedTrace*(folder: string; receipt: JsonNode) =
  if folder.len == 0: return
  try:
    var node = receipt.copy()
    node["schema"] = %"nimfactory.private-planned-completion/1.0"
    node["intent_sha256"] = %traceFileHash(folder / "intent.json")
    node["ts"] = %utcIsoNow()
    writePrivate(folder / "completion.json", $node & "\n")
  except CatchableError:
    stderr.writeLine("NimFactory: private planned completion unavailable")
