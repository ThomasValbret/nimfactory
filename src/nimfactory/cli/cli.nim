## Thin CLI surface (F16 / F-08): NDJSON on stdout, diagnostics on stderr,
## exit codes 0 (ok), 2 (invalid), 3 (blocked/conflict), 4 (infra/failed), 5 (checkpoint interrupt).

import std/[os, parseopt, strutils, json, sequtils, times]
import nimfactory/contracts/[errors, result, ports, validate]
import nimfactory/runtime/executor/types
import nimfactory/application/compose
import nimfactory/runtime/executor/executor
import nimfactory/mission/pipeline
import nimfactory/project/pipeline
import nimfactory/project/store
import nimfactory/application/project_view
import nimfactory/application/project_command
import nimfactory/application/provider_catalog
import nimfactory/application/campaign as campaignApp
import nimfactory/application/campaign_state

const
  ExitOk* = 0
  ExitInvalid* = 2
  ExitBlocked* = 3
  ExitFailed* = 4
  ## Conceptual F16 interrupt code is 130 (handled via POSIX SIGINT _exit(130) in nimfactory_cli.nim);
  ## M1 graph --checkpoint-after uses 5 so Wave B M1 scripts can distinguish checkpoint interrupts.
  ExitInterrupted* = 5

var gCliCmdSeq: int = 0

type
  CliOptions = object
    cmd: string
    sub: string
    graph: string
    store: string
    runId: string
    mode: string
    maxConcurrency: int
    pipeCapacity: int
    pipePolicy: string
    checkpointAfter: int
    deadlineMs: int64
    input: string
    jsonMode: bool
    help: bool
    err: string
    repo: string
    symptom: string
    oracle: string
    worktree: string
    route: string
    localModel: string
    target: string
    diagnosis: string
    constraint: string
    cwd: string
    projectId: string
    objective: string
    refinement: string
    artifactDir: string
    replayFirst: string
    historicalProvenance: string
    commandId: string
    expectedPlanVersion: int
    hasExpectedPlanVersion: bool
    pauseAfterStep: bool
    maxSteps: int
    maxAgentIterations: int
    verifierRepair: bool
    deliveryPolicy: string
    deliveryOracle: string
    previewCommand: string
    exampleInput: string
    deliveryBranch: string
    afterSeq: int64
    limit: int
    envelopePath: string
    envelopeJson: string
    stepId: string
    assignee: string
    role: string
    mandateKey: string
    reason: string
    approved: bool
    hasApproved: bool
    toolName: string
    requestId: string
    execute: bool
    resetStatus: bool
    typedRecipePath: string
    provider: string
    providerBaseUrl: string
    catalogPath: string
    campaignOutput: string
    campaignCandidate: string
    allowPaid: bool
    clarifyAnswersJson: string
    positional: seq[string]

proc writeHuman(msg: string) =
  stderr.writeLine(msg)

proc writeMachine(node: JsonNode) =
  stdout.writeLine($node)

proc usage() =
  writeHuman("""
nimfactory — local deterministic execution (M1/M2)

Commands:
  campaign version
  campaign prepare|run --input MANIFEST --out ROOT [--authorize-candidate SHA --allow-paid]
  campaign inspect|diagnose --out ROOT
  providers list|models|prices|refresh|import|inspect [--provider ID] [--base-url URL] [--catalog PATH] [--input PATH]
  validate --graph PATH
  run --graph PATH --store PATH --run-id ID [options]
  resume --store PATH --run-id ID --graph PATH [options]
  inspect --store PATH --run-id ID
  events --store PATH --run-id ID [--after-seq N] [--limit N]
  mission-fix --repo PATH --oracle PATH --route api|local [options]
  project create|ask|revise|step|status|resume|run|pause|abort|reassign|reassign-step|confirm|approve-step|reject-step|attach-recipe|clarify|publish-revision|inspect-candidate|preview-candidate|accept-candidate|deliver-local|rollback-local|reconcile-delivery|restore-delivery|compare-tracks|promote-recipe|invalidate-convention|snapshot --store PATH [options]

Options:
  --mode sequential|concurrent
  --max-concurrency N
  --pipe-capacity N
  --pipe-policy wait|reject|spill
  --checkpoint-after N
  --deadline-ms N
  --input PATH
  --after-seq N         events pagination lower bound (exclusive)
  --limit N             events page size (default 100)
  --repo PATH           fixture repo root for mission-fix
  --symptom PATH        pilot symptom file (or repo/SYMPTOM.md)
  --oracle PATH         reception tests directory (required)
  --worktree PATH       empty/new apply directory (refuse if occupied)
  --route api|local
  --replay-first PATH   historical first raw for project step (no new bill)
  --historical-provenance TEXT  provenance note for replayed first attempt
  --local-model NAME    ollama model for local micro-patch route
  --target PATH         local: established file to patch
  --diagnosis TEXT      local: established diagnosis
  --constraint TEXT     local: constraint to preserve
  --cwd PATH            project root (AGENTS.md + src/)
  --project-id ID       project id (default default)
  --objective TEXT      initial pilot request (project create/ask)
  --refinement TEXT     pilot precision (project revise)
  --artifact-dir PATH   write plan/mandate/verify artifacts
  --command-id ID       idempotent project write command key
  --expected-plan-version N  optimistic concurrency guard
  --pause-after-step    project run stops after one successful step
  --max-steps N, --max-workflow-steps N   project workflow ceiling
  --max-agent-iterations N              independent coder ReAct ceiling (default 12, max 16)
  --verifier-repair                     opt in to one persistent verifier repair cycle
  --delivery-policy build_and_verify|deliver_local_on_success
  --oracle-path PATH    external Python delivery oracle (exact PASS on success)
  --preview-command CMD executable delivery check
  --example-input TEXT  optional preview input
  --delivery-branch NAME
  --envelope PATH       JSON CommandEnvelope file
  --envelope-json JSON  inline JSON CommandEnvelope
  --step-id ID          target step_id for reassign/confirm/approve-step/reject-step
  --assignee TEXT       assignee for reassign
  --role TEXT           role for reassign
  --mandate-key KEY     mandate_key for reassign
  --reset-status        reset blocked/interrupted step to pending on reassign
  --reason TEXT         reason for abort, confirm, approve-step or reject-step
  --approved            approve confirmation (project confirm)
  --deny                deny confirmation (project confirm)
  --tool-name TEXT      tool_name for project confirm
  --request-id ID       request_id for project confirm
  --execute             project resume continues running steps after rehydrate
  --typed-recipe PATH   optional typed recipe JSON (attach / ask gate)
  --clarify-answers JSON  framing answers for clarify (array of {question,answer})
  --json                machine mode (stdout JSON only; default)
""")

proc takeValue(p: var OptParser): string =
  if p.val.len > 0:
    return p.val
  p.next()
  if p.kind == cmdArgument:
    return p.key
  ""

proc parseIntFlag(val, flagName: string; err: var string; minVal = low(int)): int =
  if val.len == 0:
    if err.len == 0:
      err = "missing integer value for --" & flagName
    return 0
  try:
    result = parseInt(val)
    if result < minVal:
      if err.len == 0:
        err = "integer out of range for --" & flagName & ": " & val & " (minimum " & $minVal & ")"
  except ValueError:
    if err.len == 0:
      err = "invalid integer for --" & flagName & ": " & val

proc parseBiggestIntFlag(val, flagName: string; err: var string; minVal = low(int64)): int64 =
  if val.len == 0:
    if err.len == 0:
      err = "missing integer value for --" & flagName
    return 0
  try:
    result = parseBiggestInt(val).int64
    if result < minVal:
      if err.len == 0:
        err = "integer out of range for --" & flagName & ": " & val & " (minimum " & $minVal & ")"
  except ValueError:
    if err.len == 0:
      err = "invalid integer for --" & flagName & ": " & val

proc parseArgs(args: seq[string]): CliOptions =
  result.mode = "sequential"
  result.maxConcurrency = 2
  result.pipeCapacity = 8
  result.pipePolicy = "wait"
  result.checkpointAfter = 0
  result.deadlineMs = 0
  result.jsonMode = true
  result.route = "api"
  result.localModel = "qwen2.5-coder:7b"
  result.projectId = "default"
  result.expectedPlanVersion = -1
  result.hasExpectedPlanVersion = false
  result.afterSeq = 0
  result.limit = 100
  result.positional = @[]
  if args.len == 0:
    result.help = true
    return
  result.cmd = args[0]
  var rest = args[1..^1]
  if result.cmd in ["project", "providers", "campaign"] and rest.len > 0 and not rest[0].startsWith("-"):
    result.sub = rest[0]
    rest = rest[1..^1]
  var p = initOptParser(rest, shortNoVal = {'h'},
                        longNoVal = @["json", "human", "help",
                                      "pause-after-step", "approved", "deny",
                                      "execute", "reset-status", "allow-paid", "verifier-repair"])
  while true:
    p.next()
    case p.kind
    of cmdEnd: break
    of cmdShortOption, cmdLongOption:
      case p.key
      of "out": result.campaignOutput = takeValue(p)
      of "authorize-candidate": result.campaignCandidate = takeValue(p)
      of "allow-paid": result.allowPaid = true
      of "provider":
        result.provider = takeValue(p)
      of "base-url":
        result.providerBaseUrl = takeValue(p)
      of "catalog":
        result.catalogPath = takeValue(p)
      of "graph":
        result.graph = takeValue(p)
      of "store":
        result.store = takeValue(p)
      of "run-id":
        result.runId = takeValue(p)
      of "mode":
        result.mode = takeValue(p)
      of "max-concurrency":
        result.maxConcurrency = parseIntFlag(takeValue(p), "max-concurrency", result.err, minVal = 1)
      of "pipe-capacity":
        result.pipeCapacity = parseIntFlag(takeValue(p), "pipe-capacity", result.err, minVal = 1)
      of "pipe-policy":
        result.pipePolicy = takeValue(p)
      of "checkpoint-after":
        result.checkpointAfter = parseIntFlag(takeValue(p), "checkpoint-after", result.err, minVal = 0)
      of "deadline-ms":
        result.deadlineMs = parseBiggestIntFlag(takeValue(p), "deadline-ms", result.err, minVal = 0)
      of "after-seq":
        result.afterSeq = parseBiggestIntFlag(takeValue(p), "after-seq", result.err, minVal = 0)
      of "limit":
        result.limit = parseIntFlag(takeValue(p), "limit", result.err, minVal = 0)
      of "input":
        result.input = takeValue(p)
      of "repo":
        result.repo = takeValue(p)
      of "symptom":
        result.symptom = takeValue(p)
      of "oracle":
        result.oracle = takeValue(p)
      of "worktree":
        result.worktree = takeValue(p)
      of "route":
        result.route = takeValue(p)
      of "replay-first":
        result.replayFirst = takeValue(p)
      of "historical-provenance":
        result.historicalProvenance = takeValue(p)
      of "local-model":
        result.localModel = takeValue(p)
      of "target":
        result.target = takeValue(p)
      of "diagnosis":
        result.diagnosis = takeValue(p)
      of "constraint":
        result.constraint = takeValue(p)
      of "cwd":
        result.cwd = takeValue(p)
      of "project-id":
        result.projectId = takeValue(p)
      of "objective":
        result.objective = takeValue(p)
      of "refinement":
        result.refinement = takeValue(p)
      of "artifact-dir":
        result.artifactDir = takeValue(p)
      of "command-id":
        result.commandId = takeValue(p)
      of "expected-plan-version":
        result.expectedPlanVersion = parseIntFlag(takeValue(p), "expected-plan-version", result.err, minVal = 0)
        result.hasExpectedPlanVersion = true
      of "pause-after-step":
        result.pauseAfterStep = true
      of "max-steps", "max-workflow-steps":
        result.maxSteps = parseIntFlag(takeValue(p), "max-workflow-steps", result.err, minVal = 0)
      of "verifier-repair":
        if p.val.len > 0: result.err = "--verifier-repair takes no value"
        else: result.verifierRepair = true
      of "max-agent-iterations":
        result.maxAgentIterations = parseIntFlag(takeValue(p), "max-agent-iterations", result.err, minVal = 1)
      of "delivery-policy":
        result.deliveryPolicy = takeValue(p)
      of "oracle-path":
        result.deliveryOracle = takeValue(p)
      of "preview-command":
        result.previewCommand = takeValue(p)
      of "example-input":
        result.exampleInput = takeValue(p)
      of "delivery-branch":
        result.deliveryBranch = takeValue(p)
      of "envelope":
        result.envelopePath = takeValue(p)
      of "envelope-json":
        result.envelopeJson = takeValue(p)
      of "step-id":
        result.stepId = takeValue(p)
      of "assignee":
        result.assignee = takeValue(p)
      of "role":
        result.role = takeValue(p)
      of "mandate-key":
        result.mandateKey = takeValue(p)
      of "reset-status":
        result.resetStatus = true
      of "reason":
        result.reason = takeValue(p)
      of "approved":
        result.approved = true
        result.hasApproved = true
      of "deny":
        result.approved = false
        result.hasApproved = true
      of "tool-name":
        result.toolName = takeValue(p)
      of "request-id":
        result.requestId = takeValue(p)
      of "execute":
        result.execute = true
      of "typed-recipe", "typed_recipe", "recipe-path":
        result.typedRecipePath = takeValue(p)
      of "clarify-answers", "clarify_answers", "answers":
        result.clarifyAnswersJson = takeValue(p)
      of "json":
        result.jsonMode = true
      of "human":
        result.jsonMode = false
      of "h", "help":
        result.help = true
      else:
        result.err = "unknown option: " & p.key
    of cmdArgument:
      result.positional.add(p.key)

proc toConfig(o: CliOptions): ExecConfig =
  result = defaultExecConfig()
  result.mode = parseExecMode(o.mode)
  result.maxConcurrency = o.maxConcurrency
  result.pipeCapacity = o.pipeCapacity
  result.pipePolicy = parsePipePolicy(o.pipePolicy)
  result.checkpointAfter = o.checkpointAfter
  result.deadlineMs = o.deadlineMs
  if o.store.len > 0:
    result.spillDir = o.store & ".spill"

proc loadInputs(o: CliOptions): JsonNode =
  var path = o.input
  if path.len == 0:
    let fallback = "tests/fixtures/m1/input.json"
    if fileExists(fallback):
      path = fallback
  if path.len == 0:
    return %*{"start": newJObject()}
  if not fileExists(path):
    raise newFactoryError(fecMissingRequiredInput, "input file not found: " & path, phase = "cli")
  parseJsonStrict(readFile(path))

proc statusExit(st: ExecStatus): int =
  case st
  of esCompleted: ExitOk
  of esInterrupted: ExitInterrupted
  of esCancelled: ExitInterrupted
  of esTimedOut: ExitFailed
  of esFailed: ExitFailed

proc factoryErrorExit(e: ref FactoryError): int =
  if e.phase == "executor" and "pipe full" in e.msg:
    return ExitFailed
  case e.code
  of fecValidationFailed, fecMissingRequiredInput, fecSchemaMismatch,
     fecDuplicateKey, fecNonFiniteNumber, fecInvalidJson,
     fecUnsupportedCapability, fecDependencyCycle, fecUnknownRequiredFeature:
    ExitInvalid
  of fecCheckFailed, fecLeaseConflict, fecPlanVersionConflict,
     fecBudgetExhausted, fecSafetyGateDenied, fecStaleSnapshot,
     fecOracleBoundaryViolation, fecEffectOutcomeUnknown:
    ExitBlocked

proc projectVerdictExit(verdict: string; ok: bool): int =
  if ok:
    return ExitOk
  case verdict
  of "invalid", "missing", "unsupported_command", "command_conflict":
    ExitInvalid
  of "blocked", "stale_plan_version", "command_active", "already_running",
     "already_exists", "lease_conflict", "revise_plan_needed",
     "recovery_exhausted", "reflection_exhausted", "verify_failed",
     "proof_stale", "step_ceiling", "revise_equivalent", "plan_failed",
     "parse_failed", "nothing_pending", "aborted", "model_cannot_fix",
     "multi_proposal_refused", "delivery_pending", "delivery_stale", "delivery_uncertain",
     "delivery_reconciliation_required", "reconciliation_required":
    ExitBlocked
  else:
    ExitFailed

proc mintCliCommandId(sub: string): string =
  inc gCliCmdSeq
  let ms = (epochTime() * 1000.0).int64
  "cli-" & sub & "-" & $getCurrentProcessId() & "-" & $ms & "-" & $gCliCmdSeq

proc subToCommandKind(sub: string; pauseAfterStep: bool): string =
  case sub
  of "create": CreateProjectCommand
  of "ask": AskPlanCommand
  of "revise": RevisePlanCommand
  of "step": StepCommand
  of "run":
    if pauseAfterStep: PauseAfterStepCommand else: RunCommand
  of "pause": PauseCommand
  of "resume": ResumeCommand
  of "abort": AbortCommand
  of "reassign", "reassign-step": ReassignStepCommand
  of "confirm": ConfirmResponseCommand
  of "approve-step", "approve_step": ApproveStepCommand
  of "reject-step", "reject_step": RejectStepCommand
  of "attach-recipe", "attach_typed_recipe", "attach-typed-recipe":
    AttachTypedRecipeCommand
  of "clarify", "clarify-framing", "clarify_framing": ClarifyFramingCommand
  of "publish-revision", "publish_revision", "publish": PublishRevisionCommand
  of "inspect-candidate", "inspect_candidate": InspectCandidateCommand
  of "preview-candidate", "preview_candidate": PreviewCandidateCommand
  of "accept-candidate", "accept_candidate": AcceptCandidateCommand
  of "deliver-local", "deliver_local": DeliverLocalCommand
  of "rollback-local", "rollback_local": RollbackLocalCommand
  of "reconcile-delivery", "reconcile_delivery": ReconcileDeliveryCommand
  of "restore-delivery", "restore_delivery": RestoreDeliveryCommand
  of "compare-tracks", "compare_tracks": CompareTracksCommand
  of "promote-recipe", "promote_recipe": PromoteRecipeCommand
  of "invalidate-convention", "invalidate_convention": InvalidateConventionCommand
  of "save-workflow-draft", "save_workflow_draft": SaveWorkflowDraftCommand
  of "publish-workflow-draft", "publish_workflow_draft": PublishWorkflowDraftCommand
  of "edit-candidate-file", "edit_candidate_file": EditCandidateFileCommand
  else: ""

proc buildCliEnvelope(o: CliOptions; preq: ProjectRequest): CommandEnvelope =
  if o.envelopePath.len > 0 or o.envelopeJson.len > 0:
    let raw =
      if o.envelopeJson.len > 0:
        o.envelopeJson
      else:
        if not fileExists(o.envelopePath):
          raise newFactoryError(fecMissingRequiredInput,
            "envelope file not found: " & o.envelopePath, phase = "cli")
        readFile(o.envelopePath)
    return commandEnvelopeFromJsonStrict(raw)

  let kind = subToCommandKind(o.sub, o.pauseAfterStep)
  if kind.len == 0:
    raise newFactoryError(fecValidationFailed,
      "unknown project subcommand: " & o.sub, phase = "cli")

  let cid =
    if preq.commandId.len > 0: preq.commandId
    else: mintCliCommandId(o.sub)

  var payload = newJObject()
  if preq.objective.len > 0: payload["objective"] = %preq.objective
  if preq.refinement.len > 0: payload["refinement"] = %preq.refinement
  if preq.pauseAfterStep: payload["pause_after_step"] = %true
  if preq.maxSteps > 0: payload["max_steps"] = %preq.maxSteps
  if preq.maxAgentIterations > 0: payload["max_agent_iterations"] = %preq.maxAgentIterations
  if preq.verifierRepair: payload["verifier_repair"] = %true
  if preq.deliveryPolicy.len > 0: payload["delivery_policy"] = %preq.deliveryPolicy
  if preq.oraclePath.len > 0: payload["oracle_path"] = %preq.oraclePath
  if preq.previewCommand.len > 0: payload["preview_command"] = %preq.previewCommand
  if preq.exampleInput.len > 0: payload["example_input"] = %preq.exampleInput
  if preq.deliveryBranch.len > 0: payload["delivery_branch"] = %preq.deliveryBranch
  if o.sub == "resume":
    payload["execute"] = %o.execute
  if o.stepId.len > 0: payload["step_id"] = %o.stepId
  if o.assignee.len > 0: payload["assignee"] = %o.assignee
  if o.role.len > 0: payload["role"] = %o.role
  if o.mandateKey.len > 0: payload["mandate_key"] = %o.mandateKey
  if o.resetStatus: payload["reset_status"] = %true
  if o.reason.len > 0: payload["reason"] = %o.reason
  if o.hasApproved: payload["approved"] = %o.approved
  if o.toolName.len > 0: payload["tool_name"] = %o.toolName
  if o.requestId.len > 0: payload["request_id"] = %o.requestId
  if o.typedRecipePath.len > 0: payload["typed_recipe_path"] = %o.typedRecipePath
  if o.clarifyAnswersJson.len > 0:
    try:
      payload["clarify_answers"] = parseJson(o.clarifyAnswersJson)
    except CatchableError:
      payload["clarify_answers_raw"] = %o.clarifyAnswersJson

  CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: cid,
    kind: kind,
    projectId: preq.projectId,
    expectedPlanVersion: preq.expectedPlanVersion,
    hasExpectedPlanVersion: preq.expectPlanVersion,
    payload: payload
  )

proc runCli*(args: seq[string]): int =
  let o = parseArgs(args)
  if o.help or o.cmd in ["-h", "--help", "help"]:
    usage()
    return if o.cmd.len == 0: ExitInvalid else: ExitOk
  if o.err.len > 0:
    writeHuman(o.err)
    return ExitInvalid
  if o.verifierRepair and (o.cmd != "project" or o.sub notin ["run", "resume"]):
    writeHuman("--verifier-repair belongs to project run/resume")
    return ExitInvalid
  if o.cmd != "campaign" and (o.campaignOutput.len > 0 or o.campaignCandidate.len > 0 or o.allowPaid):
    writeHuman("--out, --authorize-candidate and --allow-paid belong to campaign commands")
    return ExitInvalid
  if o.cmd != "providers" and
      (o.provider.len > 0 or o.providerBaseUrl.len > 0 or o.catalogPath.len > 0):
    writeHuman("--provider, --base-url and --catalog belong to providers commands; configure project roles with NIMFACTORY_PROVIDER / NIMFACTORY_MODEL")
    return ExitInvalid
  try:
    case o.cmd
    of "campaign":
      try:
        var response: JsonNode
        case o.sub
        of "version":
          response = %*{"schema": "nimfactory.campaign-binary/0.1", "ok": true,
            "candidate_sha": campaignApp.CampaignSourceSha,
            "source_tree": campaignApp.CampaignSourceTree,
            "build_clean": campaignApp.CampaignBuildClean, "inference_calls": 0}
        of "inspect":
          if o.campaignOutput.len == 0: raise newException(ValueError, "campaign inspect requires --out")
          response = readCampaignState(o.campaignOutput)
        of "diagnose":
          if o.campaignOutput.len == 0 or o.allowPaid or o.campaignCandidate.len > 0 or o.input.len > 0:
            raise newException(ValueError, "campaign diagnose only requires --out")
          try:
            response = campaignApp.diagnoseCampaign(o.campaignOutput)
          except CatchableError:
            raise newException(ValueError, "campaign diagnosis unavailable")
        of "prepare", "run":
          if o.input.len == 0 or o.campaignOutput.len == 0:
            raise newException(ValueError, "campaign requires --input and --out")
          response = if o.sub == "prepare": campaignApp.prepareCampaign(o.input, o.campaignOutput)
            else: campaignApp.runCampaign(o.input, o.campaignOutput, o.campaignCandidate, o.allowPaid)
        else: raise newException(ValueError, "campaign expects version, prepare, run, inspect or diagnose")
        writeMachine(response)
        return if o.sub == "inspect" or response{"ok"}.getBool: ExitOk else: ExitBlocked
      except ValueError as e:
        writeMachine(%*{"command": "campaign", "ok": false, "status": "refused", "reason": e.msg})
        return ExitInvalid
    of "providers":
      try:
        let response = providerCommand(o.sub, o.provider, o.providerBaseUrl,
          o.catalogPath, o.input)
        writeMachine(response)
        return if response{"ok"}.getBool: ExitOk else: ExitFailed
      except ValueError as e:
        writeMachine(%*{"command": "providers", "ok": false,
          "verdict": "invalid", "message": e.msg, "inference_calls": 0})
        return ExitInvalid
    of "validate":
      if o.graph.len == 0:
        writeHuman("validate requires --graph")
        return ExitInvalid
      let r = validateGraphFile(o.graph)
      writeMachine(%*{
        "command": "validate",
        "status": $r.status,
        "diagnostics": r.diagnostics.mapIt(%*{
          "code": it.code, "phase": it.phase, "message": it.message
        }),
        "error": r.errorReason
      })
      if r.status == rsOk: return ExitOk
      elif r.status == rsBlocked: return ExitBlocked
      else: return ExitInvalid
    of "run":
      if o.graph.len == 0 or o.store.len == 0 or o.runId.len == 0:
        writeHuman("run requires --graph --store --run-id")
        return ExitInvalid
      let report = runDemoGraph(o.store, o.graph, o.runId, loadInputs(o), toConfig(o))
      writeMachine(reportToJson(report))
      return statusExit(report.status)
    of "resume":
      if o.graph.len == 0 or o.store.len == 0 or o.runId.len == 0:
        writeHuman("resume requires --graph --store --run-id")
        return ExitInvalid
      var cfg = toConfig(o)
      cfg.checkpointAfter = 0
      let report = resumeDemoGraph(o.store, o.graph, o.runId, cfg)
      writeMachine(reportToJson(report))
      return statusExit(report.status)
    of "inspect":
      if o.store.len == 0 or o.runId.len == 0:
        writeHuman("inspect requires --store --run-id")
        return ExitInvalid
      writeMachine(%*{
        "command": "inspect",
        "run": inspectRun(o.store, o.runId)
      })
      return ExitOk
    of "events":
      if o.store.len == 0 or o.runId.len == 0:
        writeHuman("events requires --store --run-id")
        return ExitInvalid
      let ev = listEvents(o.store, o.runId, o.afterSeq, o.limit)
      if ev.kind == JArray:
        for e in ev:
          writeMachine(e)
      else:
        writeMachine(ev)
      return ExitOk
    of "mission-fix":
      if o.repo.len == 0:
        writeHuman("mission-fix requires --repo")
        return ExitInvalid
      if o.oracle.len == 0:
        writeHuman("mission-fix requires --oracle")
        return ExitInvalid
      if o.route notin ["api", "local"]:
        writeHuman("mission-fix unsupported --route: " & o.route & " (expected api|local)")
        return ExitInvalid
      if o.route == "local" and (o.target.len == 0 or o.diagnosis.len == 0):
        writeHuman("mission-fix --route local requires --target and --diagnosis")
        return ExitInvalid
      var req = defaultMissionRequest()
      req.repoRoot = o.repo
      req.symptomPath = o.symptom
      req.oracleDir = o.oracle
      req.worktreeRoot = o.worktree
      req.route = o.route
      req.localModel = o.localModel
      req.targetFile = o.target
      req.diagnosis = o.diagnosis
      req.constraint = o.constraint
      let report = runMission(req)
      var outNode = reportToJson(report)
      outNode["command"] = %"mission-fix"
      writeMachine(outNode)
      if report.ok: return ExitOk
      if report.verdict == "api_unavailable": return ExitFailed
      if report.verdict == "oracle_missing": return ExitInvalid
      return ExitFailed
    of "project":
      let hasEnvelope = o.envelopePath.len > 0 or o.envelopeJson.len > 0
      if o.sub.len == 0 and not hasEnvelope:
        writeHuman("project requires subcommand: create|ask|revise|step|status|resume|run|pause|abort|reassign|reassign-step|confirm|approve-step|reject-step|attach-recipe|clarify|publish-revision|inspect-candidate|preview-candidate|accept-candidate|deliver-local|rollback-local|reconcile-delivery|restore-delivery|compare-tracks|promote-recipe|invalidate-convention|snapshot")
        return ExitInvalid
      if o.sub == "snapshot":
        if o.store.len == 0 or o.projectId.len == 0:
          writeHuman("project snapshot requires --store and --project-id")
          writeMachine(%*{"ok": false, "verdict": "invalid", "message": "project snapshot requires --store and --project-id"})
          return ExitInvalid
        writeMachine(readProjectView(o.store, o.projectId))
        return ExitOk

      var preq = defaultProjectRequest()
      preq.storePath = o.store
      preq.projectId = o.projectId
      preq.cwd = o.cwd
      preq.objective = o.objective
      preq.refinement = o.refinement
      preq.route = o.route
      preq.replayFirstPath = o.replayFirst
      preq.historicalProvenance = o.historicalProvenance
      preq.worktree = o.worktree
      preq.artifactDir = o.artifactDir
      preq.commandId = o.commandId
      preq.pauseAfterStep = o.pauseAfterStep
      preq.maxSteps = o.maxSteps
      preq.maxAgentIterations = o.maxAgentIterations
      preq.verifierRepair = o.verifierRepair
      preq.deliveryPolicy = o.deliveryPolicy
      preq.oraclePath = o.deliveryOracle
      preq.previewCommand = o.previewCommand
      preq.exampleInput = o.exampleInput
      preq.deliveryBranch = o.deliveryBranch
      if o.hasExpectedPlanVersion:
        preq.expectedPlanVersion = o.expectedPlanVersion
        preq.expectPlanVersion = true
      if preq.objective.len == 0 and o.positional.len > 0:
        preq.objective = o.positional.join(" ")
      if preq.refinement.len == 0 and o.sub in ["revise", "run"] and o.positional.len > 0:
        preq.refinement = o.positional.join(" ")
      if o.typedRecipePath.len > 0:
        preq.typedRecipePath = o.typedRecipePath
      if o.clarifyAnswersJson.len > 0:
        try:
          preq.clarifyAnswers = parseJson(o.clarifyAnswersJson)
        except CatchableError:
          writeHuman("invalid --clarify-answers JSON")
          return ExitInvalid

      var prep: ProjectReport
      if o.sub == "status" and not hasEnvelope:
        prep = projectStatus(preq)
      else:
        if o.route != "api":
          writeHuman("project " & o.sub & " unsupported --route: " & o.route & " (expected api)")
          return ExitInvalid
        if o.store.len == 0:
          writeHuman("project " & (if o.sub.len > 0: o.sub else: "command") & " requires --store")
          writeMachine(%*{"ok": false, "verdict": "invalid", "message": "project command requires --store"})
          return ExitInvalid
        let env = buildCliEnvelope(o, preq)
        preq.projectId = env.projectId
        prep = executeCommand(o.store, env, preq)

      var outNode =
        if prep.report.isNil: %*{"command": "project", "sub": o.sub}
        else: prep.report
      outNode["ok"] = %prep.ok
      outNode["verdict"] = %prep.verdict
      outNode["message"] = %prep.message
      outNode["run_id"] = %projectRunId(preq.projectId)
      writeMachine(outNode)
      return projectVerdictExit(prep.verdict, prep.ok)
    else:
      writeHuman("unknown command: " & o.cmd)
      usage()
      return ExitInvalid
  except ProjectMissing as e:
    writeHuman("error: " & e.msg)
    writeMachine(%*{"ok": false, "verdict": "missing", "error": e.msg})
    return ExitInvalid
  except JsonParsingError as e:
    writeHuman("error: " & e.msg)
    writeMachine(%*{"ok": false, "verdict": "invalid", "code": $fecInvalidJson, "error": e.msg})
    return ExitInvalid
  except FactoryError as e:
    writeHuman("error: " & e.msg)
    writeMachine(%*{
      "ok": false,
      "error": e.msg,
      "code": $e.code,
      "phase": e.phase
    })
    return factoryErrorExit(e)
  except CatchableError as e:
    writeHuman("error: " & e.msg)
    writeMachine(%*{"ok": false, "error": e.msg})
    return ExitFailed
