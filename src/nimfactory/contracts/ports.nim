## Normative v0.1 + v0.2 ports for NimFactory.
## Pure contract interfaces (zero SDK, SQLite, or HTTP imports).

import std/json
import ./ids
import ./result
import ./errors
import ./validate
import ./checks
import ./canonical
import ./context
import ./agent_capabilities
import ./provider_execution
export context.ModelBinding
export provider_execution

const
  BrokerPreSendRejectionCodes* = ["provider_unavailable", "broker_not_configured",
    "budget_exhausted", "provider_configuration", "unsupported_provider",
    "local_only_conflict", "structured_output_unsupported", "trace_unavailable",
    "generation_options_invalid", "generation_option_unsupported", "profile_admission_denied",
    "campaign_admission_denied"]
  CommandEnvelopeSchema* = "nimfactory.command-envelope/0.2"
  ValidCommandKinds* = [
    "create_project",
    "ask_plan",
    "revise_plan",
    "step",
    "run",
    "pause",
    "pause_after_step",
    "resume",
    "abort",
    "reassign_step",
    "confirm_response",
    "approve_step",
    "reject_step",
    "attach_typed_recipe",
    "clarify_framing",
    "publish_revision",
    "inspect_candidate",
    "preview_candidate",
    "accept_candidate",
    "deliver_local",
    "rollback_local",
    "reconcile_delivery",
    "restore_delivery",
    "compare_tracks",
    "promote_recipe",
    "invalidate_convention",
    "save_workflow_draft",
    "publish_workflow_draft",
    "edit_candidate_file"
  ]

type
  ArtifactManifest* = object
    id*: ArtifactRef
    hashAlg*: string
    hash*: string
    mime*: string
    size*: int64
    origin*: string

  PutResult* = object
    id*: ArtifactRef
    created*: bool

  ActivationKey* = object
    missionId*: string
    planVersion*: int
    stepId*: string
    branch*: string

  Lease* = object
    attemptId*: string
    epoch*: int
    owner*: string
    expiresAt*: int64

  AcquireKind* = enum
    aqAcquired = "acquired"
    aqBusy = "busy"
    aqRecovered = "recovered"

  AcquireResult* = object
    kind*: AcquireKind
    lease*: Lease

  AttemptOutcome* = enum
    aoSucceeded = "succeeded"
    aoFailed = "failed"
    aoUnknown = "unknown"
    aoReleased = "released"

  LeaseSnapshot* = object
    found*: bool
    active*: bool
    expired*: bool
    lease*: Lease
    outcome*: string

proc activationKeyString*(key: ActivationKey): string =
  $ %*[key.missionId, key.planVersion, key.stepId, key.branch]

type

  DoneResult* = object
    ok*: bool
    reason*: string
    finalTree*: string
    missingChecks*: seq[string]
    deferredChecks*: seq[string]
    failedChecks*: seq[string]

  CommandPhase* = enum
    cpFresh
    cpActive
    cpDone
    cpAbsent

  CommandRecord* = object
    phase*: CommandPhase
    body*: JsonNode

  CommandEnvelope* = object
    schema*: string
    commandId*: string
    kind*: string
    projectId*: string
    expectedPlanVersion*: int
    hasExpectedPlanVersion*: bool
    payload*: JsonNode

  RunLeaseClaim* = object
    ok*: bool
    alreadyHeld*: bool
    holderPid*: int
    owner*: string
    lease*: Lease
    message*: string

  RunLeasePeek* = object
    active*: bool
    holderPid*: int
    holderAlive*: bool
    owner*: string
    expiresAt*: int64

  ProjectEventRow* = object
    seq*: int64
    payload*: JsonNode

  ProjectSnapshot* = object
    found*: bool
    stateJson*: string
    eventSeq*: int64
    hasLease*: bool
    executionActive*: bool  ## live run, planner, revision or step in this snapshot
    leaseStatus*: string
    leaseHolderPid*: int
    leaseOwner*: string
    leaseAttemptId*: string
    leaseEpoch*: int
    leaseExpiresAt*: int64
    recentEvents*: seq[ProjectEventRow]

  BrokerToolCall* = object
    id*: string
    name*: string
    arguments*: string ## JSON object string

  BrokerMessage* = object
    ## Thin Factory contract for structured turns. Adapters map to SDK Message;
    ## this type must not fork or re-implement nimagent.Message.
    role*: string ## system | user | assistant | tool
    content*: string
    toolCallId*: string
    toolName*: string
    toolCalls*: seq[BrokerToolCall]
    finishReason*: string

  BrokerCancelToken* = ref object
    ## Shared cancel flag for in-flight BrokerPort sends (host-owned).
    requested*: bool

  BrokerRequestOptions* = object
    ## Per-request generation options forwarded to the provider adapter.
    timeoutMs*: int = 0 ## 0 → provider default
    maxRetries*: int = -1 ## <0 → provider default; 0 disables
    temperature*: float = -1.0 ## <0 → unset
    forceJson*: bool = false
    cancel*: BrokerCancelToken
    generation*: ProviderExecutionOptions ## presence-aware, request-scoped generation contract

  BrokerRequest* = object
    binding*: ModelBinding
    systemPrompt*: string ## legacy Qual A / planner path
    userPrompt*: string
    messages*: seq[BrokerMessage] ## structured turns; when non-empty, preferred over flatten
    toolsSchema*: JsonNode ## native tool schemas (OpenAI/Gemini/Anthropic shape)
    options*: BrokerRequestOptions
    budgetScope*: string
    attemptId*: string
    directComposition*: JsonNode ## exact host-selected direct profile; nil for native ReAct transport or low-level custom callers
    traceAgentId*: string ## optional private host diagnostic correlation; never presented to model

  BrokerCostQuote* = object
    ## Pure, non-inferential price estimate supplied by the same broker that sends.
    ## Unknown is explicit; a quote is not a reservation or a provider invoice.
    costKnown*: bool
    costMicroUsd*: string
    accountingKind*: string
    costNote*: string

  BrokerResponse* = object
    ok*: bool
    available*: bool
    route*: string
    model*: string
    providerKind*: string
    providerProtocol*: string ## transport dialect; distinct from billing identity
    structuredOutputMode*: string ## native_json | consumer_json | text
    rawText*: string
    normalizedText*: string ## consumer text; rawText remains the original provider text
    normalizationReceipt*: JsonNode
    executionReceipt*: JsonNode ## resolved configuration, never a transport or qualification claim
    usageReceipt*: JsonNode ## counter presence; missing counters must not become measured zeros
    status*: string
    code*: string
    message*: string
    promptTokens*: int
    completionTokens*: int
    cachedTokens*: int
    reasoningTokens*: int
    usageReported*: bool
    costKnown*: bool
    costMicroUsd*: string
    accountingKind*: string
    costNote*: string
    toolCalls*: seq[BrokerToolCall] ## native assistant tool calls when structured
    finishReason*: string
    structured*: bool ## true when assistant payload came from native Message, not text flatten

  RunLimits* = object
    maxSteps*: int
    maxTokens*: int
    timeoutMs*: int64
    maxToolCalls*: int ## profiled native instance: positive ceiling; 0 inherits catalogue; negative invalid

  ConfirmRequest* = object
    missionId*: string
    stepId*: string
    commandId*: string
    toolName*: string
    reason*: string
    payload*: JsonNode

  ConfirmDecision* = object
    approved*: bool
    commandId*: string
    reason*: string

  ArtifactStore* = ref object of RootObj
  SnapshotSource* = ref object of RootObj
  RunStore* = ref object of RootObj
  BudgetLedger* = ref object of RootObj
  GraphValidator* = ref object of RootObj
  HandlerRegistry* = ref object of RootObj
  BrokerPort* = ref object of RootObj
  AgentBuilderPort* = ref object of RootObj
  ExecutorPort* = ref object of RootObj
  EvidencePort* = ref object of RootObj
  CheckRunnerPort* = ref object of RootObj

  HostServices* = object
    confirm*: proc(req: ConfirmRequest): ConfirmDecision
    acquire*: proc(key: ActivationKey): AcquireResult
    ledger*: BudgetLedger
    artifacts*: ArtifactStore
    effectGuard*: proc(phase: string): string {.closure.} ## empty permits; host checks live lease/control

  AgentSpec* = object
    roleId*: RoleId
    profileId*, profileVersion*, instanceId*: string ## exact host-selected catalogue identity; empty only for low-level custom SDK clients
    binding*: ModelBinding
    tools*: seq[ToolRef] ## required, host-authorized native tools
    optionalTools*: seq[ToolRef]
    capabilityRequests*: seq[CapabilityRequest] ## non-tool capabilities; never auto-grants tools
    capabilityPolicy*: CapabilityPolicy
    excludedPaths*: seq[string] ## host exclusions, also enforced before candidate writes
    knowledgeFragments*: seq[Fragment] ## admitted, read-only host project memory
    mandate*: MandateRef
    budgetScope*: string
    limits*: RunLimits
    context*: PrepOrder
    toolNormalizationProfile*: string ## explicit host choice; empty disables adaptations

  AgentResult* = object
    ok*: bool
    status*: string
    rawText*: string
    error*: string
    promptTokens*: int
    completionTokens*: int
    toolInvocations*: int
    brokerSends*: int ## physical BrokerPort invokes this run (≠ tool count)
    changedFiles*: seq[string]
    candidateTree*: string
    executionMode*: string ## json_patch | tooled | …
    resumeKind*: string ## recovered_result | reconcile_attempt | authorized_relaunch | ""
    toolCalls*: seq[JsonNode] ## observed tool invocations for Studio/replay
    stopReason*: string
    costMicroUsd*: string
    costKnown*: bool
    accountingKind*: string ## reported | estimated | unknown
    evidence*: seq[JsonNode]
    capabilityReceipt*: JsonNode ## preflight and actual assembly, not a success verdict
    contextReceipt*: JsonNode ## actual SDK context manifest, metadata only
    normalizationReceipt*: JsonNode
    executionReceipts*: JsonNode ## actual broker configurations, including refused attempts

  AgentHandle* = object
    run*: proc(seed: Seed): AgentResult
    runPrompt*: proc(prompt: string): AgentResult
    abort*: proc()

  SpecialistDiagnoseRequest* = object
    ## Bounded RO specialist diagnosis (Lot 3). Domain-facing; adapters own SDK.
    question*: string
    contextPack*: string          ## limited residual context only
    knowledgeFragments*: seq[Fragment]
    candidateRoot*: string
    readableFiles*: seq[string]
    allowedTools*: seq[string]    ## must be RO subset
    maxInferences*: int
    maxToolCalls*: int             ## positive instance ceiling; 0 inherits catalogue; negative refused
    timeoutMs*: int
    budgetMicroUsd*: string
    parentMandateGoal*: string
    budgetLedger*: BudgetLedger   ## M11 §4.1: shared project ledger (may be nil)
    budgetScope*: string          ## nested scope under project; empty → specialist:budget

  SpecialistDiagnoseResult* = object
    ok*: bool
    answer*: string
    status*: string
    error*: string
    toolCalls*: seq[JsonNode]
    costMicroUsd*: string
    stopReason*: string
    evidence*: seq[JsonNode]
    delegationLevel*: int         ## always 1 when SDK used

  SpecialistDiagnoseRunner* = proc(
    req: SpecialistDiagnoseRequest): SpecialistDiagnoseResult {.closure.}

  EvidenceQuery* = object
    repoRoot*: string
    pattern*: string
    maxItems*: int

  EvidenceRecord* = object
    path*: string
    snippet*: string
    artifactRef*: ArtifactRef

proc invoke*(h: AgentHandle; seed: Seed): AgentResult =
  if not h.run.isNil:
    return h.run(seed)
  if not h.runPrompt.isNil:
    return h.runPrompt(seedRenderText(seed))
  raise newException(CatchableError, "AgentHandle.run not implemented")

proc invoke*(h: AgentHandle; prompt: string): AgentResult =
  if not h.runPrompt.isNil:
    return h.runPrompt(prompt)
  if not h.run.isNil:
    return h.run(seedFromPrompt(prompt))
  raise newException(CatchableError, "AgentHandle.run not implemented")

# --- CommandEnvelope strict JSON codecs ---

const
  CommandEnvelopeRequiredFields = ["schema", "command_id", "kind", "project_id"]
  CommandEnvelopeAllowedFields = [
    "schema", "command_id", "kind", "project_id",
    "expected_plan_version", "payload"
  ]

proc commandEnvelopeToJson*(e: CommandEnvelope): JsonNode =
  result = %*{
    "schema": (if e.schema.len > 0: e.schema else: CommandEnvelopeSchema),
    "command_id": e.commandId,
    "kind": e.kind,
    "project_id": e.projectId
  }
  if e.hasExpectedPlanVersion:
    result["expected_plan_version"] = %e.expectedPlanVersion
  if not e.payload.isNil:
    result["payload"] = e.payload

proc commandEnvelopeFromJson*(node: JsonNode): CommandEnvelope =
  requireObject(node, "command_envelope")
  rejectUnknownKeys(node, CommandEnvelopeAllowedFields, "command_envelope")
  for req in CommandEnvelopeRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing command_envelope." & req, phase = "ports")
  result.schema = requireTrimmedId(node, "schema", "command_envelope")
  acceptSchema(result.schema, CommandEnvelopeSchema)
  result.commandId = requireTrimmedId(node, "command_id", "command_envelope")
  result.kind = requireTrimmedId(node, "kind", "command_envelope")
  if result.kind notin ValidCommandKinds:
    raise newFactoryError(fecValidationFailed,
      "unsupported command_envelope.kind: " & result.kind, phase = "ports")
  result.projectId = requireTrimmedId(node, "project_id", "command_envelope")
  if node.hasKey("expected_plan_version"):
    result.expectedPlanVersion = int(
      requireIntField(node, "expected_plan_version", "command_envelope", minVal = 0))
    result.hasExpectedPlanVersion = true
  if node.hasKey("payload"):
    requireObject(node["payload"], "command_envelope.payload")
    result.payload = node["payload"]
  else:
    result.payload = newJObject()

proc commandEnvelopeFromJsonStrict*(raw: string): CommandEnvelope =
  commandEnvelopeFromJson(parseJsonStrict(raw))

proc commandRequestFingerprint*(e: CommandEnvelope): string =
  let payloadObj =
    if e.payload.isNil or e.payload.kind != JObject: newJObject()
    else: e.payload
  let fp = %*{
    "kind": e.kind,
    "project_id": e.projectId,
    "has_expected_plan_version": e.hasExpectedPlanVersion,
    "expected_plan_version": (if e.hasExpectedPlanVersion: %e.expectedPlanVersion else: newJNull()),
    "payload": payloadObj
  }
  sha256Hex(canonicalJson(fp))

# --- ArtifactStore ---

method put*(s: ArtifactStore; data: string; mime, origin: string): PutResult {.base, gcsafe.} =
  raise newException(CatchableError, "ArtifactStore.put not implemented")

method read*(s: ArtifactStore; id: ArtifactRef): string {.base, gcsafe.} =
  raise newException(CatchableError, "ArtifactStore.read not implemented")

method describe*(s: ArtifactStore; id: ArtifactRef): ArtifactManifest {.base, gcsafe.} =
  raise newException(CatchableError, "ArtifactStore.describe not implemented")

# --- RunStore (v0.1 + v0.2) ---

method close*(s: RunStore) {.base, gcsafe.} =
  discard

method storagePath*(s: RunStore): string {.base, gcsafe.} =
  ""

method hasRun*(s: RunStore; runId: string): bool {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.hasRun not implemented")

method ensureRunId*(s: RunStore; runId: string) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.ensureRunId not implemented")

method putRunState*(s: RunStore; runId: string; state: JsonNode) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.putRunState not implemented")

method getRunState*(s: RunStore; runId: string): JsonNode {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.getRunState not implemented")

method currentEpoch*(s: RunStore; runId: string): int {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.currentEpoch not implemented")

method claimLease*(s: RunStore; runId: string; ownerToken: string): int {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.claimLease not implemented")

method appendEvent*(s: RunStore; runId: string; event: JsonNode) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.appendEvent not implemented")

method commitTransition*(s: RunStore; runId: string; transition: JsonNode): JsonNode {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.commitTransition not implemented")

method recover*(s: RunStore; runId: string): JsonNode {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.recover not implemented")

method invocationMayBeRequested*(s: RunStore; runId, activationId, attemptId: string): bool {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.invocationMayBeRequested not implemented")

method acquire*(s: RunStore; key: ActivationKey; ttlMs: int64; owner: string = ""): AcquireResult {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.acquire not implemented")

method heartbeat*(s: RunStore; key: ActivationKey; lease: Lease; ttlMs: int64 = 30_000): bool {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.heartbeat not implemented")

method release*(s: RunStore; key: ActivationKey; lease: Lease; outcome: AttemptOutcome) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.release not implemented")

method peekLease*(s: RunStore; key: ActivationKey): LeaseSnapshot {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.peekLease not implemented")

method commitProjectState*(s: RunStore; runId: string; key: ActivationKey; lease: Lease;
                           newState: JsonNode; expectedPlanVersion: int = -1;
                           eventKind: string = "";
                           eventPayload: JsonNode = nil) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.commitProjectState not implemented")

method recordVerdict*(s: RunStore; runId: string; checkResult: CheckResult) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.recordVerdict not implemented")

method tryMarkDone*(s: RunStore; runId: string; finalTree: string;
                    mandatoryChecks: seq[string]): DoneResult {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.tryMarkDone not implemented")

method beginCommand*(s: RunStore; env: CommandEnvelope): CommandRecord {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.beginCommand not implemented")

method finishCommand*(s: RunStore; env: CommandEnvelope; receipt: JsonNode) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.finishCommand not implemented")

method loadCommand*(s: RunStore; projectId, commandId: string): CommandRecord {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.loadCommand not implemented")

method claimProjectRunLease*(s: RunStore; projectId: string;
                             holderPid: int; schema: string): RunLeaseClaim {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.claimProjectRunLease not implemented")

method peekProjectRunLease*(s: RunStore; projectId: string): RunLeasePeek {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.peekProjectRunLease not implemented")

method releaseProjectRunLease*(s: RunStore; projectId: string;
                               holderPid: int; schema: string) {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.releaseProjectRunLease not implemented")

method readProjectSnapshot*(s: RunStore; projectId: string;
                            recentEventLimit: int): ProjectSnapshot {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.readProjectSnapshot not implemented")

method listProjectIds*(s: RunStore): seq[string] {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.listProjectIds not implemented")

method readEvents*(s: RunStore; runId: string; afterSeq: int64 = 0;
                   limit: int = 100): seq[JsonNode] {.base, gcsafe.} =
  raise newException(CatchableError, "RunStore.readEvents not implemented")

# --- BudgetLedger ---

method reserve*(l: BudgetLedger; scope, attemptId: string; maxSends: int;
                maxMicroUsd: string): JsonNode {.base, gcsafe.} =
  raise newException(CatchableError, "BudgetLedger.reserve not implemented")

method settle*(l: BudgetLedger; reservationId: string; usage: JsonNode) {.base, gcsafe.} =
  raise newException(CatchableError, "BudgetLedger.settle not implemented")

method markUnknown*(l: BudgetLedger; reservationId: string; reason: string) {.base, gcsafe.} =
  raise newException(CatchableError, "BudgetLedger.markUnknown not implemented")

method releaseBeforeSend*(l: BudgetLedger; reservationId: string) {.base, gcsafe.} =
  raise newException(CatchableError, "BudgetLedger.releaseBeforeSend not implemented")

# --- GraphValidator ---

method validate*(v: GraphValidator; graph: JsonNode): CommonResult {.base, gcsafe.} =
  raise newException(CatchableError, "GraphValidator.validate not implemented")

# --- v0.2 Ports ---

method invoke*(b: BrokerPort; req: BrokerRequest): BrokerResponse {.base.} =
  raise newException(CatchableError, "BrokerPort.invoke not implemented")

method quoteCost*(b: BrokerPort; binding: ModelBinding;
                  promptTokens, completionTokens: int;
                  cachedTokens = 0): BrokerCostQuote {.base.} =
  BrokerCostQuote(costKnown: false, costMicroUsd: "unknown",
    accountingKind: "unknown", costNote: "broker has no price catalogue")

method buildAgent*(b: AgentBuilderPort; spec: AgentSpec; host: HostServices): AgentHandle {.base.} =
  raise newException(CatchableError, "AgentBuilderPort.buildAgent not implemented")

method runGraph*(e: ExecutorPort; graphJson: JsonNode; runId: string; inputs: JsonNode): JsonNode {.base.} =
  raise newException(CatchableError, "ExecutorPort.runGraph not implemented")

method query*(e: EvidencePort; q: EvidenceQuery): seq[EvidenceRecord] {.base.} =
  raise newException(CatchableError, "EvidencePort.query not implemented")

method runCheck*(r: CheckRunnerPort; spec: CheckSpec; treeDir: string; treeId: TreeId): CheckResult {.base.} =
  raise newException(CatchableError, "CheckRunnerPort.runCheck not implemented")

method readObservation*(r: CheckRunnerPort; id: ArtifactRef): string {.base.} =
  ""
