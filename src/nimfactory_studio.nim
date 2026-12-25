## Native loopback companion to nimfactory. Built by the "studio" Nimble task.
import std/[atomics, asynchttpserver, asyncdispatch, httpcore, os, strutils, json, uri]
import nimfactory/contracts/[ports, errors, validate]
import nimfactory/application/compose
import nimfactory/application/project_view
import nimfactory/application/project_command
import nimfactory/application/provider_catalog
import nimfactory/project/pipeline
import nimfactory/studio/sources

const
  sourceDir = currentSourcePath().parentDir
  html = staticRead(sourceDir / "nimfactory/studio/shell.html")
  css = staticRead(sourceDir / "nimfactory/studio/studio.css")
  client = staticRead(sourceDir / "../build/studio/client.js")

type
  Config = object
    store, project, trees, cwd, route, artifactDir, objective, refinement: string
    port: int

  Lane = enum observation, mutation, control
  WebReply = object
    status: HttpCode
    mime, body, sources: string
  Worker = object
    # Exclusive ownership across the thread boundary. No Request, JsonNode,
    # open store, ledger or mutable project object is shared with the event loop.
    thread: Thread[ptr Worker]
    input: string
    demoDelayMs: int
    admitted: Atomic[bool]
    output: WebReply

# Separate slots keep observation and intervention available during builds.
const capacity: array[Lane, int] = [8, 8, 4]
var inUse {.threadvar.}: array[Lane, int]
var tracked {.threadvar.}: seq[string]

proc options(): Config =
  let args = commandLineParams()
  if args.len == 1 and args[0] in ["-h", "--help"]:
    quit("nimfactory-studio --store PATH --project-id ID [--trees DIR] [--port N] " &
         "[--cwd DIR] [--route api|local] " &
         "[--artifact-dir DIR] [--objective TEXT] [--refinement TEXT]", 0)
  result.port = 8085
  result.route = "api"
  var i = 0
  while i < args.len:
    if i + 1 == args.len: raise newException(ValueError, "Missing value for " & args[i])
    let value = args[i+1]
    case args[i]
    of "--store": result.store = value
    of "--project-id": result.project = value
    of "--trees":
      if not dirExists(value): raise newException(ValueError, "Unknown trees directory")
      result.trees = expandFilename(value).normalizedPath
    of "--port":
      result.port = parseInt(value)
      if result.port notin 1..65535: raise newException(ValueError, "Invalid port")
    of "--cwd": result.cwd = value
    of "--route": result.route = value
    of "--artifact-dir": result.artifactDir = value
    of "--objective": result.objective = value
    of "--refinement": result.refinement = value
    else: raise newException(ValueError, "Unknown option " & args[i])
    i += 2
  if result.store.len == 0 or result.project.len == 0:
    raise newException(ValueError, "Supply --store PATH and --project-id ID")

proc allowedHosts(): seq[string] =
  result = @["127.0.0.1", "localhost"]
  let extra = getEnv("NIMFACTORY_STUDIO_ALLOW_HOSTS")
  if extra.len > 0:
    for h in extra.split(','):
      let t = h.strip().toLowerAscii
      if t.len > 0: result.add(t)

proc localRequest(req: Request): bool =
  let authority = req.headers.getOrDefault("Host").string.toLowerAscii
  let parts = authority.split(':')
  if parts.len notin 1..2 or parts[0] notin allowedHosts(): return false
  if parts.len == 2 and (parts[1].len == 0 or not parts[1].allCharsInSet(Digits)): return false
  let origin = req.headers.getOrDefault("Origin").string
  origin.len == 0 or origin == "http://" & authority

proc listenAddr(): string =
  let raw = getEnv("NIMFACTORY_STUDIO_BIND")
  if raw.len > 0: return raw
  "127.0.0.1"

proc safeProjectSlug(pid: string): string =
  result = newStringOfCap(max(8, pid.len))
  for ch in pid:
    if ch in {'A'..'Z', 'a'..'z', '0'..'9', '-', '_'}:
      result.add(ch)
    else:
      result.add('_')
  if result.len == 0:
    result = "default"

proc projectArtifactDir(config: Config; pid: string): string =
  let effPid = if pid.len > 0: pid else: config.project
  let baseArt =
    if config.artifactDir.len > 0: config.artifactDir
    elif config.store.len > 0: parentDir(config.store) / ("studio_artifacts_" & safeProjectSlug(extractFilename(config.store)))
    else: ""
  if baseArt.len == 0:
    return ""
  if effPid == config.project:
    return baseArt
  result = baseArt / "projects" / safeProjectSlug(effPid)
  createDir(result)

proc projectWorktreeDir(config: Config; pid: string): string =
  let effPid = if pid.len > 0: pid else: config.project
  let baseRoot =
    if config.artifactDir.len > 0: config.artifactDir
    elif config.store.len > 0: parentDir(config.store) / ("studio_artifacts_" & safeProjectSlug(extractFilename(config.store)))
    else: getTempDir() / "nimfactory_studio_worktrees"
  result = baseRoot / "worktrees" / safeProjectSlug(effPid)
  createDir(result)

proc projectSourceDirs(config: Config; pid: string): seq[string] =
  let effPid = if pid.len > 0: pid else: config.project
  let pArt = projectArtifactDir(config, effPid)
  if effPid == config.project:
    if config.trees.len > 0:
      result.add(config.trees)
    if pArt.len > 0:
      result.add(pArt / "trees")
  else:
    if pArt.len > 0:
      result.add(pArt / "trees")
    if config.trees.len > 0:
      let sub = config.trees / safeProjectSlug(effPid)
      if dirExists(sub):
        result.add(sub)

proc baseProjectRequestFor(config: Config; pid: string): ProjectRequest =
  let effPid = if pid.len > 0: pid else: config.project
  result = defaultProjectRequest()
  result.storePath = config.store
  result.projectId = effPid
  ## M11 §5.1.2: destination worktree is always per-project. Source cwd stays
  ## the studio --cwd when supplied (shared fixture / multi-workflow source),
  ## otherwise falls back to the project worktree. Payload cwd still wins via
  ## applyEnvelopePayload for explicit per-project roots.
  result.worktree = projectWorktreeDir(config, effPid)
  if config.cwd.len > 0:
    result.cwd = config.cwd
  else:
    result.cwd = result.worktree
  result.route = config.route
  result.artifactDir = projectArtifactDir(config, effPid)
  if effPid == config.project:
    result.objective = config.objective
    result.refinement = config.refinement

proc baseProjectRequest(config: Config): ProjectRequest {.used.} =
  baseProjectRequestFor(config, config.project)

proc demoWorkerDelayMs(): int =
  ## Optional pause so dual-tab consultation stays observable during Studio demos.
  let raw = getEnv("NIMFACTORY_STUDIO_DEMO_DELAY_MS")
  if raw.len == 0: return 0
  try: result = parseInt(raw)
  except CatchableError: result = 0

proc writesEnabled(config: Config): bool =
  config.route in ["api", "local"]

proc readApi(config: Config; endpoint, queryString: string; trackedIds: JsonNode): WebReply =
  template reply(code: HttpCode; media, content: string) =
    result.status = code
    result.mime = media
    result.body = content
  case endpoint
  of "/api/command":
    var commandId, reqPid: string
    for key, value in decodeQuery(queryString):
      case key
      of "id": commandId = value
      of "project_id": reqPid = value
      else: discard
    if commandId.len == 0:
      reply(Http400, "application/json",
        "{\"ok\":false,\"verdict\":\"invalid\",\"message\":\"id required\"}")
      return
    let pid = if reqPid.len > 0: reqPid else: config.project
    let receipt = loadCommandReceipt(config.store, pid, commandId)
    if receipt.isNil or receipt.kind == JNull:
      reply(Http404, "application/json",
        "{\"ok\":false,\"verdict\":\"missing\",\"message\":\"Unknown command_id\"}")
    else:
      ## Readonly retransmit view: historical spend only, no new calls.
      if receipt{"status"}.getStr == "done":
        annotateSpend(receipt, 0, 0, true)
      else:
        # A durable claim can outlive a server. Never infer completion
        # from process loss, and do not echo the original command payload.
        for field in ["payload", "refinement"]:
          if receipt.hasKey(field): receipt.delete(field)
        receipt["worker_tracked"] = %((%commandId) in trackedIds)
      reply(Http200, "application/json", $receipt)
  of "/api/providers":
    let providerView = readProviderView()
    reply(Http200, "application/json", $providerView)
  of "/api/projects":
    let summary = listProjectSummaries(config.store, config.project)
    let hasSources = config.trees.len > 0 or config.artifactDir.len > 0
    result.sources = if hasSources: "1" else: "0"
    reply(Http200, "application/json", $summary)
  of "/api/snapshot":
    var reqPid = ""
    for key, value in decodeQuery(queryString):
      if key == "project_id":
        reqPid = value
    let pid = if reqPid.len > 0: reqPid else: config.project
    let objFallback = if pid == config.project: config.objective else: ""
    var snapshot = readProjectView(config.store, pid,
      allowBootstrap = (pid == config.project), objective = objFallback)
    snapshot = attachBudgetProjection(snapshot, config.store, pid)
    let srcDirs = projectSourceDirs(config, pid)
    attachPreviewTreeIdentityFromDirs(snapshot, srcDirs)
    result.sources = if srcDirs.len > 0: "1" else: "0"
    reply(Http200, "application/json", $snapshot)
  of "/api/ide/files", "/api/ide/file", "/api/ide/search":
    var pid, zone, path, hash, query: string
    for key, value in decodeQuery(queryString):
      case key
      of "project_id": pid = value
      of "zone": zone = value
      of "path": path = value
      of "tree": hash = value
      of "q": query = value
      else: discard
    if pid.len == 0 or zone notin ["source", "candidate"]:
      reply(Http400, "application/json", $(%*{"message":"project_id and valid zone required"}))
      return
    let snapshot = readProjectView(config.store, pid)
    let data =
      if endpoint == "/api/ide/files": ideFiles(snapshot, zone)
      elif endpoint == "/api/ide/search": searchIdeFiles(snapshot, zone, query, hash)
      else: readIdeFile(snapshot, zone, path, hash)
    if data == nil:
      reply(Http404, "application/json", $(%*{"message":"File or tree unavailable, stale or outside IDE limits"}))
    else:
      reply(Http200, "application/json", $data)
  of "/api/source":
    var stepId, treeHash, reqPid: string
    for key, value in decodeQuery(queryString):
      case key
      of "step": stepId = value
      of "tree": treeHash = value
      of "project_id": reqPid = value
      else: discard
    if stepId.len == 0 or stepId in [".", ".."] or
       stepId.find({'/', '\\', ':', '\0'}) >= 0 or
       treeHash.len == 0 or treeHash in [".", ".."] or
       treeHash.find({'/', '\\', ':', '\0'}) >= 0:
      reply(Http404, "text/plain", "Accepted source unavailable")
      return
    let pid = if reqPid.len > 0: reqPid else: config.project
    let snapshot = readProjectView(config.store, pid)
    let srcDirs = projectSourceDirs(config, pid)
    ## Prefer merged recipe_nodes (execution overlay) then plain steps.
    var lookup = newJArray()
    if snapshot{"recipe_nodes"} != nil and snapshot{"recipe_nodes"}.kind == JArray:
      for n in snapshot["recipe_nodes"]: lookup.add(n)
    for step in snapshot{"steps"}:
      lookup.add(step)
    for step in lookup:
      if step{"id"}.getStr == stepId and
         step{"accepted_tree_hash"}.getStr == treeHash:
        let source = readAcceptedSourceFromDirs(srcDirs, step)
        if source != nil:
          reply(Http200, "application/json", $source)
          return
    reply(Http404, "text/plain", "Accepted source unavailable")
  else: reply(Http404, "text/plain", "Not found")

proc intervention(command: string): bool =
  command in [PauseCommand, AbortCommand, ConfirmResponseCommand, ApproveStepCommand, RejectStepCommand]

proc accepted(env: CommandEnvelope): WebReply =
  WebReply(status: Http202, mime: "application/json", body: $(%*{
    "schema": CommandSchema, "status": "active", "accepted": true,
    "command": env.kind, "project_id": env.projectId, "command_id": env.commandId}))

proc runCommandWorker(w: ptr Worker; config: Config; env: CommandEnvelope): WebReply =
  result.mime = "application/json"
  try:
    let preq = applyEnvelopePayload(env, baseProjectRequestFor(config, env.projectId))
    if env.kind == AskPlanCommand and preq.objective.len == 0:
      raise newFactoryError(fecValidationFailed, "objective required for ask_plan", phase = "command")
    let prep = executeCommand(preq.storePath, env, preq, proc() =
      w.admitted.store(true, moRelease)
      if w.demoDelayMs > 0: sleep(w.demoDelayMs))
    if prep.verdict == "command_active": return accepted(env)
    result.status =
      if prep.ok or prep.report{"replayed"}.getBool: Http200
      elif prep.verdict in ["command_conflict", "stale_plan_version", "stale_delivery_effect",
                            "already_running", "already_exists", "lease_conflict", "aborted"]: Http409
      elif prep.verdict == "missing": Http404
      elif prep.verdict == "invalid": Http400
      else: Http422
    result.body = $prep.report
  except FactoryError as e:
    result.status =
      if e.code in {fecPlanVersionConflict, fecLeaseConflict}: Http409
      elif e.code in {fecValidationFailed, fecInvalidJson, fecSchemaMismatch}: Http400
      elif e.code == fecMissingRequiredInput: Http404
      else: Http422
    result.body = $(%*{"schema": CommandSchema, "command": env.kind,
      "command_id": env.commandId, "project_id": env.projectId,
      "ok": false, "verdict": "command_failed", "code": $e.code, "message": e.msg})

proc workerThread(w: ptr Worker) {.thread, gcsafe.} =
  try:
    {.cast(gcsafe).}:
      let data = parseJson(w.input)
      let config = data["config"].to(Config)
      if data.hasKey("env"):
        let env = commandEnvelopeFromJsonStrict($data["env"])
        w.output = runCommandWorker(w, config, env)
      else:
        w.output = readApi(config, data["path"].getStr, data["query"].getStr, data{"tracked"})
  except ProjectMissing:
    w.output = WebReply(status: Http404, mime: "text/plain", body: "Project unavailable")
  except CatchableError:
    w.output = WebReply(status: Http503, mime: "text/plain", body: "Unable to serve project")

proc disposeWorker(w: ptr Worker; lane: Lane; cid: string) =
  if cid.len > 0:
    let index = tracked.find(cid)
    if index >= 0: tracked.delete(index)
  dec inUse[lane]
  reset(w[])
  deallocShared(w)

proc collect(w: ptr Worker; lane: Lane; cid: string): Future[void] {.async.} =
  while running(w.thread): await sleepAsync(10)
  joinThread(w.thread)
  disposeWorker(w, lane, cid)

proc dispatch(config: Config; env = CommandEnvelope(); path = ""; query = "";
              respondAsync = false): Future[WebReply] {.async.} =
  let lane = if path.len > 0: observation
             elif intervention(env.kind): control
             else: mutation
  if inUse[lane] >= capacity[lane]:
    return WebReply(status: Http503, mime: "application/json",
      body: $(%*{"ok": false, "verdict": "studio_busy", "message": "Studio occupé",
                 "command_id": env.commandId, "project_id": env.projectId, "command": env.kind}))
  let data = %*{"config":config, "path":path, "query":query}
  if path == "/api/command":
    # Snapshot on the event loop. The reader never touches the live threadvar.
    data["tracked"] = %tracked
  if lane != observation: data["env"] = commandEnvelopeToJson(env)
  let w = createShared(Worker)
  if respondAsync and lane == mutation: w.demoDelayMs = demoWorkerDelayMs()
  w.input = $data
  try:
    createThread(w.thread, workerThread, w)
  except CatchableError:
    reset(w[])
    deallocShared(w)
    raise
  inc inUse[lane]
  if lane != observation: tracked.add(env.commandId)
  # A disconnected client never owns the lifetime of the worker.
  while running(w.thread) and not (respondAsync and w.admitted.load(moAcquire)):
    await sleepAsync(10)
  if respondAsync and w.admitted.load(moAcquire):
    asyncCheck collect(w, lane, env.commandId)
    return accepted(env)
  # Synchronize with the producer before reading its exclusive output.
  joinThread(w.thread)
  result = move(w.output)
  disposeWorker(w, lane, env.commandId)

proc run(config: Config) =
  ## Bootstrap view without opening FileBudgetLedger (GC registry unsafe for async).
  discard readProjectView(config.store, config.project, allowBootstrap = true,
                          objective = config.objective)
  let server = newAsyncHttpServer()
  proc serveRequest(req: Request) {.async, gcsafe.} =
    var headers = newHttpHeaders({
      "X-Content-Type-Options":"nosniff", "Cache-Control":"no-store",
      "Content-Security-Policy":"default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'",
      "Referrer-Policy":"no-referrer"})
    template reply(code: HttpCode; mime, content: string) =
      headers["Content-Type"] = mime
      await req.respond(code, content, headers)
    if not localRequest(req):
      reply(Http403, "text/plain", "Local requests only")
      return
    try:
      case req.reqMethod
      of HttpGet:
        case req.url.path
        of "/": reply(Http200, "text/html; charset=utf-8", html)
        of "/studio.css": reply(Http200, "text/css; charset=utf-8", css)
        of "/studio.js": reply(Http200, "text/javascript; charset=utf-8", client)
        of "/api/command", "/api/providers", "/api/projects", "/api/snapshot", "/api/ide/files",
           "/api/ide/file", "/api/ide/search", "/api/source":
          let response = await dispatch(config, path = req.url.path, query = req.url.query)
          if response.sources.len > 0:
            headers["X-Studio-Sources"] = response.sources
            headers["X-Studio-Writes"] = if writesEnabled(config): "1" else: "0"
          reply(response.status, response.mime, response.body)
        else: reply(Http404, "text/plain", "Not found")
      of HttpPost:
        if req.url.path != "/api/command":
          reply(Http404, "text/plain", "Not found")
          return
        if not writesEnabled(config):
          reply(Http503, "application/json",
            "{\"ok\":false,\"verdict\":\"writes_disabled\",\"message\":\"Studio write route requires --route api or --route local\"}")
          return
        if req.body.len > 1_000_000:
          reply(Http413, "application/json",
            "{\"ok\":false,\"verdict\":\"invalid\",\"message\":\"Body too large\"}")
          return
        var body: JsonNode
        var env: CommandEnvelope
        try:
          {.cast(gcsafe).}:
            body = parseJsonStrict(req.body)
        except CatchableError as e:
          reply(Http400, "application/json",
            $(%*{"ok": false, "verdict": "invalid", "message": e.msg}))
          return
        try:
          {.cast(gcsafe).}:
            env = normalizeToCommandEnvelope(body, config.project)
        except FactoryError as e:
          let v =
            if "unsupported command_envelope.kind" in e.msg: "unsupported_command"
            else: "invalid"
          reply(Http400, "application/json",
            $(%*{"ok": false, "verdict": v, "code": $e.code, "message": e.msg}))
          return
        let command = env.kind
        if command == RevisePlanCommand and not env.hasExpectedPlanVersion:
          reply(Http400, "application/json",
            "{\"ok\":false,\"verdict\":\"invalid\",\"message\":\"expected_plan_version required\"}")
          return
        # Legacy callers still receive the final HTTP result for ask/revise,
        # etc. Waiting for it is asynchronous on the server in both modes.
        var respondAsync = command in [RunCommand, ResumeCommand, PauseAfterStepCommand]
        for value in seq[string](req.headers.getOrDefault("Prefer")):
          for preference in value.split(','):
            if preference.strip().toLowerAscii == "respond-async": respondAsync = true
        let response = await dispatch(config, env, respondAsync = respondAsync)
        reply(response.status, response.mime, response.body)
      of HttpOptions:
        headers["Allow"] = "GET, POST, OPTIONS"
        reply(Http204, "text/plain", "")
      else:
        headers["Allow"] = "GET, POST, OPTIONS"
        reply(Http405, "text/plain", "Method not allowed")
    except ProjectMissing:
      reply(Http404, "text/plain", "Project unavailable")
    except CatchableError:
      reply(Http503, "text/plain", "Unable to serve project")
  let bindHost = listenAddr()
  server.listen(Port(config.port), bindHost)
  echo "NimFactory Studio  http://", bindHost, ":", config.port
  while true:
    waitFor server.acceptRequest(serveRequest)

when isMainModule:
  try: run(options())
  except CatchableError as error:
    stderr.writeLine(error.msg)
    quit(1)
