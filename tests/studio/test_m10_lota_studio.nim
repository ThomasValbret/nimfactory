## M10 Lot A2 — Studio optional fields, create→plan idempotence, production
## server parity with CLI. Chromium clicks via scripts/m10_lota_chromium_studio.py
## when STUDIO_URL is provided by the helper harness below.

import std/[json, os, osproc, strutils, strtabs, streams, tempfiles, times, unittest, options, tables]
import nimfactory/contracts/ports
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/pipeline
import ../e2e/lib/[studio_driver, mock_llm]

let root = currentSourcePath().parentDir.parentDir.parentDir
let requireChromium = getEnv("NIMFACTORY_REQUIRE_CHROMIUM") == "1"

suite "M10 LotA Studio optional fields and codec":
  test "plan_delta null and active_step null guarded in client":
    let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
    check "isPlainObject" in clientSrc
    check "plan_delta" in clientSrc
    check "active_step" in clientSrc
    check "isPlainObject(delta)" in clientSrc
    check "isPlainObject(active)" in clientSrc

  test "create_project receipt exposes plan_delta null":
    let tmp = createTempDir("nf-m10-a2-", "")
    defer: removeDir(tmp)
    let storePath = tmp / "store.sqlite"
    var base = defaultProjectRequest()
    base.storePath = storePath
    base.projectId = "wf-empty"
    base.cwd = tmp
    base.objective = "Nouveau workflow"
    let env = CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "cmd-create-1",
      kind: CreateProjectCommand,
      projectId: "wf-empty",
      expectedPlanVersion: 0,
      payload: %*{"objective": "Nouveau workflow", "cwd": tmp,
                  "plan_delta": newJNull(), "active_step": newJNull()}
    )
    let created = executeCommand(storePath, env, base)
    check created.ok
    check not created.report.isNil
    let receipt = created.report
    check receipt{"plan_delta"}.kind == JNull
    check receipt{"active_step"}.kind == JNull
    let boot = bootstrapProjectView("wf-empty", "Nouveau workflow")
    check boot{"workflow","active_step"}.kind == JNull

  test "normalize tolerates null optional payload fields":
    let raw = %*{
      "schema": "nimfactory.command-envelope/0.2",
      "command_id": "cmd-opt-1",
      "kind": "ask_plan",
      "project_id": "p1",
      "payload": {"objective": "hi", "plan_delta": newJNull(), "active_step": newJNull()}
    }
    let env = normalizeToCommandEnvelope(raw)
    check env.schema == CommandEnvelopeSchema
    check env.kind == "ask_plan"

suite "M10 LotA Studio production create/plan idempotence":
  test "HTTP create + ask_plan; CLI replay; second same id; stale revision":
    ## Nim unittest skip() only marks SKIPPED — the body still runs. Guard with
    ## if/else. Never call start() with binary=none + repoRoot (strict resolve
    ## raises BinaryMissingError). CI builds nimfactory-studio before this witness.
    let studioOpt = resolveStudioBinary(root, strict = false)
    if studioOpt.isNone:
      echo "SKIP_STUDIO_BIN_MISSING — build nimfactory-studio to qualify A2 E2E"
      echo "CI must run: nim e scripts/build_studio.nims before this witness"
      check not requireChromium
    else:
      let studioBin = studioOpt.get()
      let tmp = createTempDir("nf-m10-a2-prod-", "")
      defer: removeDir(tmp)
      let storePath = tmp / "studio.db"
      let art = tmp / "art"
      createDir(art)
      let cwd = tmp / "cwd"
      createDir(cwd)
      writeFile(cwd / "README.md", "# empty project\n")

      # Real deterministic run: no model inference after publishing the plan.
      let brief = "Vérifier hello.py qui affiche exactement bonjour"
      writeFile(cwd / "hello.py", "print('bonjour')\n")
      let token = "command_case:" & $(%*{"schema":"nimfactory.command-case/0.1",
        "argv":["python3","hello.py"],"exit_code":0,"timeout_ms":5000,
        "stdout_exact":"bonjour\n"})
      let checks = @["file_exists:hello.py", token]
      let plan = %*{"summary":"Vérification seule","hypothesis":"","optional_question":"",
        "final_criteria":checks,"objective_contract":{
          "schema":"nimfactory.objective/0.1","goal":brief,"checks":checks,
          "expected_files":["hello.py"],"excluded_paths":[],"toolchain":"python"},
        "steps":[{"id":"check","title":"Contrôler le programme","depends_on":[],
          "assigned_role":"verifier","execution_mode":"deterministic_verify",
          "postconditions":checks}],
        "mandate_sketch":{"goal":brief,"constraints":[],"exclusions":[],"files_likely":["hello.py"]}}
      let mockSrv = newMockLlmServer().start()
      defer: mockSrv.stop()
      mockSrv.enqueue(initMockResponse(content = $plan))
      mockSrv.setRoleRule("tu proposes un plan", initMockResponse(content = $plan))

      var stEnv = mockSrv.envOverrides()
      stEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"
      stEnv["NIMFACTORY_REQUIRE_BRIEF_COVERAGE"] = "0"
      ## Concrete binary only — never none(Option) into start().
      let sess = initStudioSession(binary = some(studioBin), repoRoot = some(root))
      discard sess.start(
        store = storePath,
        projectId = "studio_empty",
        cwd = some(cwd),
        route = "api",
        artifactDir = some(art),
        objective = brief,
        extraEnv = stEnv,
        startupTimeoutS = 20.0,
      )
      defer: discard sess.stop()

      let createRes = sess.postCommand(
        "create_project", "cmd-a2-create",
        projectId = some("studio_empty"),
        objective = some(brief),
        extraPayload = some(%*{"plan_delta": newJNull(), "active_step": newJNull()}))
      check createRes.status in [200, 201, 202]
      if createRes.jsonData.isSome:
        let createBody = createRes.jsonData.get()
        if createBody.hasKey("plan_delta"):
          check createBody{"plan_delta"}.kind == JNull

      let askHttp = sess.postCommand(
        "ask_plan", "cmd-a2-ask",
        projectId = some("studio_empty"),
        objective = some(brief))
      check askHttp.status in [200, 202]
      var askDone =
        if askHttp.jsonData.isSome: askHttp.jsonData.get() else: newJObject()
      if askHttp.status == 202:
        askDone = sess.waitCommandDone("cmd-a2-ask", timeoutS = 45.0,
                                       projectId = some("studio_empty"))

      check askDone{"ok"}.getBool
      check sess.getSnapshot().currentPlanVersion == 1

      ## CLI same command_id → historical receipt / zero new spend.
      var cliReq = defaultProjectRequest()
      cliReq.storePath = storePath
      cliReq.projectId = "studio_empty"
      cliReq.cwd = cwd
      cliReq.objective = brief
      cliReq.route = "api"
      cliReq.artifactDir = art
      cliReq.commandId = "cmd-a2-ask"
      let cliReplay = executeProjectCommand(AskPlanCommand, cliReq)
      check cliReplay.report{"replayed"}.getBool or
            cliReplay.report{"historical_receipt"}.getBool or
            cliReplay.report{"new_provider_calls"}.getInt == 0

      ## Second POST same command_id → one effect.
      let askAgain = sess.postCommand(
        "ask_plan", "cmd-a2-ask",
        projectId = some("studio_empty"),
        objective = some(brief))
      check askAgain.status in [200, 202]
      var againBody =
        if askAgain.jsonData.isSome: askAgain.jsonData.get() else: newJObject()
      if askAgain.status == 202:
        againBody = sess.waitCommandDone("cmd-a2-ask", timeoutS = 30.0,
                                         projectId = some("studio_empty"))
      check againBody{"new_provider_calls"}.getInt == 0 or
            againBody{"replayed"}.getBool or
            againBody{"historical_receipt"}.getBool

      ## Concurrent distinct command on old revision → conflict or serialize.
      let conflict = sess.postCommand(
        "revise_plan", "cmd-a2-rev-old",
        projectId = some("studio_empty"),
        expectedPlanVersion = some(0),
        refinement = some("amend"))
      check conflict.status in [200, 202, 409, 400]

      let snap = sess.getSnapshot()
      check snap.schema == "nimfactory.studio/v1"

      ## Browser qualification mandatory for CI/R6; otherwise report missing browser.
      # Nim findExe follows symlinks by default, which may escape the venv.
      # Use the exact interpreter provisioned by CI/the qualification runner.
      let configuredPy = getEnv("NIMFACTORY_CHROMIUM_PYTHON")
      let py = if configuredPy.len > 0: configuredPy
               else: findExe("python3", followSymlinks = false)
      let script = root / "scripts" / "m10_lota_chromium_studio.py"
      var playwrightOk = false
      if py.len > 0:
        let probe = execCmdEx(quoteShell(py) & " -c \"import playwright; print('ok')\"")
        playwrightOk = probe.exitCode == 0 and "ok" in probe.output
        if not playwrightOk:
          echo "Playwright import failed via ", py, ": ", probe.output
      if py.len > 0 and fileExists(script) and playwrightOk:
        var env = newStringTable(modeCaseSensitive)
        for k, v in envPairs():
          env[k] = v
        env["STUDIO_URL"] = sess.baseUrl
        env["PROJECT_ID"] = "studio_empty"
        let outJson = tmp / "chromium_receipt.json"
        env["OUT_JSON"] = outJson
        let opts = {poUsePath, poStdErrToStdOut}
        let p = startProcess(py, args = @[script], env = env, options = opts)
        let exitCode = p.waitForExit(180_000)
        let output = p.outputStream.readAll()
        p.close()
        echo "chromium_exit=", exitCode
        echo output
        check exitCode == 0
        check fileExists(outJson)
        if fileExists(outJson):
          let receipt = parseFile(outJson)
          check receipt{"ok"}.getBool
          check receipt{"page_errors"}.len == 0
          check receipt{"run_proof","verdict"}.getStr == "done"
          check receipt{"run_proof","project_id"}.getStr == "studio_empty"
          check receipt{"run_proof","accepted_tree_hash"}.getStr.len > 0
          check receipt{"run_proof","provider_calls"}.getInt(-1) == 0
          check receipt{"created_via_ui"}.getBool
          if exitCode == 0 and receipt{"ok"}.getBool and
             receipt{"run_proof","verdict"}.getStr == "done" and
             receipt{"run_proof","accepted_tree_hash"}.getStr.len > 0:
            echo "NF_R6_STUDIO_CHROMIUM_RUN_OK"
      else:
        echo "SKIP_CHROMIUM_MISSING — browser path NOT qualified"
        check not requireChromium

echo "test_m10_lota_studio: ok"
