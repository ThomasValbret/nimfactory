## Application composition root: wires concrete RunStore, CheckRunner, & NimAgentBrokerAdapter.

import std/[json, os, strutils]
import nimfactory/contracts/[errors, result, ports]
import nimfactory/graph/[types, codec, validator]
import nimfactory/artifacts/store
import nimfactory/runtime/journal/run_store
import nimfactory/runtime/executor
import nimfactory/adapters/nimagent/broker_adapter
import nimfactory/adapters/checks
import nimfactory/adapters/nimagent
import nimfactory/adapters/nimgraph/human_bridge
import nimfactory/mission/provider
import nimfactory/budget/budget
import nimfactory/project/[pipeline, verify]
import nimfactory/application/[project_view, project_command]

registerDefaultBroker(newNimAgentBrokerAdapter())
let defaultCheckArtStore = newDirectoryArtifactStore(getTempDir() / "nimfactory_check_artifacts")
registerDefaultArtifactStore(defaultCheckArtStore)
registerDefaultCheckRunner(newCheckRunner(defaultCheckArtStore))

proc newDefaultAgentBuilder*(broker: BrokerPort = nil; workspaceRoot = ""): AgentBuilderPort =
  let b = if not broker.isNil: broker else: getDefaultBroker()
  newNimagentAgentBuilder(broker = b, workspaceRoot = workspaceRoot)

proc withRequestCheckPorts*(req: ProjectRequest): ProjectRequest =
  ## Bind production ports: agent builder, checks, and durable project budget ledger.
  result = req
  if result.agentBuilder.isNil:
    result.agentBuilder = newDefaultAgentBuilder(workspaceRoot = result.cwd)
  if result.tooledAgentRun.isNil:
    result.tooledAgentRun = defaultTooledAgentRunner()
  if result.specialistRun.isNil and not result.agentBuilder.isNil:
    result.specialistRun = defaultSpecialistRunner(result.agentBuilder)
  if result.artifactStore.isNil:
    let baseDir =
      if result.artifactDir.len > 0: result.artifactDir / "check_artifacts"
      else: getTempDir() / "nimfactory_check_artifacts"
    result.artifactStore = newDirectoryArtifactStore(baseDir)
  if result.checkRunner.isNil:
    result.checkRunner = newCheckRunner(result.artifactStore)
  ## M11 §4.1: CLI + Studio reopen the same durable project ledger when absent.
  if result.budgetLedger.isNil and result.storePath.len > 0 and
     result.projectId.strip().len > 0:
    result.budgetLedger = openProjectBudgetLedger(result.storePath, result.projectId)

template bindForCall(name, original: untyped) =
  # A caller-supplied (e.g. campaign) ledger remains owned by the caller.
  let name = withRequestCheckPorts(original)
  defer:
    if original.budgetLedger.isNil and name.budgetLedger of FileBudgetLedger:
      closeFileBudgetLedger(FileBudgetLedger(name.budgetLedger))

type
  AppContext* = object
    registry*: ExecutableRegistry
    graph*: GraphSpec
    store*: RunStore

proc newDemoRegistry*(): ExecutableRegistry =
  result = newExecutableRegistry()
  registerDemoHandlers(result)

proc loadGraphFile*(path: string): GraphSpec =
  if not fileExists(path):
    raise newFactoryError(fecMissingRequiredInput, "graph not found: " & path,
      phase = "cli")
  graphFromJson(parseJson(readFile(path)))

proc validateGraphFile*(path: string): CommonResult =
  let reg = newDemoRegistry()
  let g = loadGraphFile(path)
  validateGraphSpec(reg.descriptors, g)

proc openAppStore*(storePath: string): RunStore =
  let parent = splitPath(storePath).head
  if parent.len > 0:
    createDir(parent)
  newSqliteRunStore(storePath)

proc openAppReadonlyStore*(storePath: string): RunStore =
  newReadonlySqliteRunStore(storePath)

proc openProjectStore*(storePath: string): RunStore =
  openAppStore(storePath)

proc runDemoGraph*(storePath, graphPath, runId: string; inputs: JsonNode;
                   config: ExecConfig): ExecReport =
  let reg = newDemoRegistry()
  let g = loadGraphFile(graphPath)
  let store = openAppStore(storePath)
  defer: store.close()
  runGraph(store, reg, g, runId, inputs, config)

proc resumeDemoGraph*(storePath, graphPath, runId: string;
                      config: ExecConfig): ExecReport =
  let reg = newDemoRegistry()
  let g = loadGraphFile(graphPath)
  let store = openAppStore(storePath)
  defer: store.close()
  if not store.hasRun(runId):
    raise newFactoryError(fecMissingRequiredInput,
      "unknown run_id (refuse resume without creating state): " & runId,
      phase = "cli")
  resumeGraph(store, reg, g, runId, config)

proc inspectRun*(storePath, runId: string): JsonNode =
  if storePath.len == 0 or not fileExists(storePath):
    raise newFactoryError(fecMissingRequiredInput,
      "store not found (refuse inspect without creating state): " & storePath,
      phase = "cli")
  let store = openAppReadonlyStore(storePath)
  defer: store.close()
  if not store.hasRun(runId):
    raise newFactoryError(fecMissingRequiredInput,
      "unknown run_id (refuse inspect without creating state): " & runId,
      phase = "cli")
  store.recover(runId)

proc listEvents*(storePath, runId: string; afterSeq: int64 = 0; limit: int = 100): JsonNode =
  if storePath.len == 0 or not fileExists(storePath):
    raise newFactoryError(fecMissingRequiredInput,
      "store not found (refuse events without creating state): " & storePath,
      phase = "cli")
  let store = openAppReadonlyStore(storePath)
  defer: store.close()
  if not store.hasRun(runId):
    raise newFactoryError(fecMissingRequiredInput,
      "unknown run_id (refuse events without creating state): " & runId,
      phase = "cli")
  let evs = store.readEvents(runId, afterSeq, limit)
  result = newJArray()
  for ev in evs:
    result.add(ev)

# --- Path-opening application wrappers (2-arity DI split over RunStore) ---

proc readProjectView*(path, projectId: string; allowBootstrap = false;
                      objective = ""): JsonNode =
  if path.len == 0 or projectId.len == 0 or not fileExists(path):
    return project_view.readProjectView(nil, projectId, allowBootstrap, objective)
  let store = openAppReadonlyStore(path)
  defer: store.close()
  result = project_view.readProjectView(store, projectId, allowBootstrap, objective)
  ## Budget projection is attached by attachBudgetProjection (not here): opening
  ## FileBudgetLedger touches a GC global registry and must not run under
  ## Studio's {.async, gcsafe.} serveRequest → readProjectView path.

proc attachBudgetProjection*(view: JsonNode; storePath, projectId: string): JsonNode =
  ## Attach durable budget fields. Call from sync / cast(gcsafe) contexts only.
  result = view
  if result.isNil or result.kind != JObject:
    return
  if storePath.len == 0 or projectId.strip().len == 0:
    result["budget"] = %*{
      "schema": "nimfactory.budget-projection/0.1",
      "ledger_present": false,
      "blocked": false
    }
    return
  try:
    let ledger = openProjectBudgetLedger(storePath, projectId)
    defer: closeFileBudgetLedger(ledger)
    result["budget"] = budgetProjection(ledger, "default/" & sanitizeProjectId(projectId))
  except CatchableError:
    result["budget"] = %*{
      "schema": "nimfactory.budget-projection/0.1",
      "ledger_present": false,
      "blocked": false
    }

proc loadCommandReceipt*(storePath, projectId, commandId: string): JsonNode =
  if storePath.len == 0 or projectId.len == 0 or commandId.len == 0 or
     not fileExists(storePath):
    return newJNull()
  let store = openAppReadonlyStore(storePath)
  defer: store.close()
  project_command.loadCommandReceipt(store, projectId, commandId)

proc projectAsk*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0 or req.cwd.len == 0 or req.objective.len == 0:
    return pipeline.projectAsk(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  pipeline.projectAsk(store, boundReq)

proc projectRevise*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0:
    return pipeline.projectRevise(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  pipeline.projectRevise(store, boundReq)

proc projectStep*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0:
    return pipeline.projectStep(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  pipeline.projectStep(store, boundReq)

proc projectStatus*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0:
    return pipeline.projectStatus(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  pipeline.projectStatus(store, boundReq)

proc projectResume*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0:
    return pipeline.projectResume(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  pipeline.projectResume(store, boundReq)

proc projectRun*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0 or (req.cwd.len == 0 and req.objective.len == 0):
    return pipeline.projectRun(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  pipeline.projectRun(store, boundReq)

proc executeRevisePlan*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0:
    return project_command.executeRevisePlan(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  project_command.executeRevisePlan(store, boundReq)

proc executeAskPlan*(req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0 or req.projectId.len == 0 or req.objective.len == 0:
    return project_command.executeAskPlan(nil, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  project_command.executeAskPlan(store, boundReq)

proc performProjectCommand*(command: string; req: ProjectRequest): ProjectReport =
  if req.storePath.len == 0:
    return project_command.performProjectCommand(nil, command, req)
  let store = openAppStore(req.storePath)
  defer: store.close()
  project_command.performProjectCommand(store, command, req)

proc executeCommand*(storePath: string; env: CommandEnvelope;
                     baseReq: ProjectRequest = defaultProjectRequest();
                     onAdmitted: proc() = nil): ProjectReport =
  if storePath.len == 0:
    return project_command.executeCommand(nil, env, baseReq)
  var effBase = baseReq
  if effBase.artifactDir.len == 0 and not env.payload.isNil and
     env.payload.kind == JObject and env.payload{"artifact_dir"}.getStr("").len > 0:
    effBase.artifactDir = env.payload{"artifact_dir"}.getStr("")
  ## Bind durable budget ledger + agent ports for every Studio/CLI command entry.
  bindForCall(boundReq, effBase)
  let store = openAppStore(storePath)
  defer: store.close()
  result = project_command.executeCommand(store, env, boundReq, onAdmitted)
  if result.ok and env.kind in [ApproveStepCommand, RejectStepCommand]:
    syncProjectHumanGateFromReport(result.report)

proc executeProjectCommand*(command: string; req: ProjectRequest): ProjectReport =
  if command == RevisePlanCommand:
    return executeRevisePlan(req)
  if command == AskPlanCommand:
    return executeAskPlan(req)
  if command notin [RunCommand, PauseAfterStepCommand, ResumeCommand] or
     req.storePath.len == 0:
    return project_command.executeProjectCommand(nil, command, req)
  bindForCall(boundReq, req)
  let store = openAppStore(boundReq.storePath)
  defer: store.close()
  project_command.executeProjectCommand(store, command, boundReq)

proc listProjectSummaries*(storePath: string; defaultProjectId: string = ""): JsonNode =
  if storePath.len == 0 or not fileExists(storePath):
    return project_view.listProjectSummaries(nil, defaultProjectId)
  let store = openAppReadonlyStore(storePath)
  defer: store.close()
  project_view.listProjectSummaries(store, defaultProjectId)
