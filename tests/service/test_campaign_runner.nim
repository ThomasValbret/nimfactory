## Real project engine campaigns against loopback HTTP; no provider credentials
## or remote model calls. The oracle is outside the generated project tree.
import std/[json, os, osproc, strutils, tempfiles, times, unittest]
import nimfactory/application/[campaign, campaign_state]
import nimfactory/contracts/ports
import nimfactory/runtime/journal/run_store
import ../helpers/mock_openai_server

when defined(posix):
  import std/posix

if paramCount() == 3 and paramStr(1) == "reject-preparation":
  try:
    discard prepareCampaign(paramStr(2), paramStr(3))
    quit(1)
  except CatchableError:
    quit(0)

const Mission = "Créer hello.py qui affiche exactement bonjour"

proc writeOracle(root: string; fail = false): string =
  result = root / "oracle.py"
  writeFile(result, "import os, pathlib\n" &
    "tree = pathlib.Path(os.environ['NF_CANDIDATE_TREE'])\n" &
    "assert (tree / 'hello.py').read_text() == 'print(\"bonjour\")\\n'\n" &
    (if fail: "raise AssertionError('independent oracle refuses this candidate')\n"
     else: "print('CAMPAIGN_ORACLE_PASS')\n"))

proc target(id, model, url: string): JsonNode =
  %*{"id": id, "provider": "lmstudio", "model": model, "base_url": url,
     "generation": {}, "local_only": true}

proc scenario(id, phase, oracle: string): JsonNode =
  %*{"id": id, "phase": phase, "objective": Mission,
     "coder_mode": "json_patch", "max_steps": 6, "max_agent_iterations": 8,
     "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "independent-result",
       "kind": "oracle", "oracle_ref": oracle, "mandatory": true,
       "timeout_ms": 5000,
       "expect": {"has_exit_code": true, "exit_code": 0,
                  "stdout_contains": ["CAMPAIGN_ORACLE_PASS"]}}}

proc manifest(root: string; targets: JsonNode; includeMain = true;
              maxSends = 20; failOracle = false): tuple[path: string, value: JsonNode] =
  let oracle = writeOracle(root, failOracle)
  var scenarios = %*[scenario("preflight", "prequal", oracle)]
  if includeMain: scenarios.add(scenario("mission", "main", oracle))
  result.value = %*{"schema": "nimfactory.campaign/0.1", "id": "loopback-fixture",
    "candidate_sha": CampaignSourceSha,
    "budget": {"ceiling_microusd": "10000000", "max_sends": maxSends},
    "targets": targets, "scenarios": scenarios}
  result.path = root / "campaign.json"
  writeFile(result.path, $result.value)

proc queueSuccess(srv: MockOpenAiServer; cases = 1) =
  for _ in 0..<cases:
    srv.enqueue(ruleMatch(@[], readFile("tests/fixtures/mock_llm/objective_contract_plan.json")))
    srv.enqueue(ruleMatch(@[], readFile("fixtures/hello_empty/inject/step_hello.json")))

proc caseRow(report: JsonNode; targetId, scenarioId: string): JsonNode =
  for row in report{"cases"}.getElems:
    if row{"target_id"}.getStr == targetId and row{"scenario_id"}.getStr == scenarioId:
      return row
  newJNull()

proc safelyRefused(manifestPath, root: string; allowPaid = false): bool =
  try:
    let report = runCampaign(manifestPath, root, authorizeCandidate = CampaignSourceSha,
                             allowPaid = allowPaid)
    for row in report{"cases"}.getElems:
      if row{"status"}.getStr == "qualified": return false
    result = report{"status"}.getStr notin ["completed", "qualified"]
  except CatchableError:
    result = true

suite "provider independent campaign runner":
  test "preparation has no send; prequalification and main use the engine and replay sends nothing":
    let tmp = createTempDir("nf-campaign-runner-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv, 2)
    let m = manifest(tmp, %*[target("first", "fixture-a", srv.baseUrl())])
    withMockOpenAiEnv(srv):
      let prepared = prepareCampaign(m.path, tmp / "run")
      check srv.requestCount() == 0
      check prepared{"cases"}.len == 2
      let completed = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check caseRow(completed, "first", "preflight"){"status"}.getStr == "qualified"
      check caseRow(completed, "first", "mission"){"status"}.getStr == "qualified"
      check srv.requestCount() == 4
      let before = srv.requestCount()
      let replay = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check caseRow(replay, "first", "mission"){"status"}.getStr == "qualified"
      check srv.requestCount() == before
      for request in srv.capturedRequests():
        check parseJson(request["body"].getStr){"model"}.getStr == "fixture-a"

  test "scenario rounds preserve journal positions, separate gates and a single ledger":
    let tmp = createTempDir("nf-rounds-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv, 6)
    let m = manifest(tmp, %*[target("a", "fixture-a", srv.baseUrl()),
      target("b", "fixture-b", srv.baseUrl())])
    let wire = m.value.copy()
    wire["scenarios"].add(scenario("second", "main", tmp / "oracle.py"))
    wire["scenario_rounds"] = %*["second","mission"]
    writeFile(m.path, $wire)
    withMockOpenAiEnv(srv):
      let prepared = prepareCampaign(m.path, tmp / "run")
      check srv.requestCount() == 0
      let done = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check done["ok"].getBool
      for i, position in [1,5,3,2,6,4]:
        check prepared["cases"][i]{"schedule_position"}.getInt == position
        check done["cases"][i]{"schedule_position"}.getInt == position
        check done["cases"][i]["budget_before"]["sends_spent"].getInt == (position-1)*2
        check done["cases"][i]["budget_after"]["sends_spent"].getInt == position*2
      discard runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check srv.requestCount() == 12
      wire["scenario_rounds"] = %*["mission","second"]
      writeFile(m.path, $wire)
      check safelyRefused(m.path, tmp / "run")
      check srv.requestCount() == 12

  test "a limited series leaves the next series funded and never replays":
    let tmp = createTempDir("nf-isolated-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv)
    srv.enqueue(ruleMatch(@[], readFile("tests/fixtures/mock_llm/objective_contract_plan.json")))
    queueSuccess(srv)
    let m = manifest(tmp, %*[target("a", "fixture-a", srv.baseUrl())])
    let wire = m.value.copy()
    wire["scenarios"].add(scenario("second", "main", tmp / "oracle.py"))
    wire["budget"]["series"] = %*[
      {"scenario_id":"preflight","ceiling_microusd":"2000000","max_sends":2},
      {"scenario_id":"mission","ceiling_microusd":"2000000","max_sends":1},
      {"scenario_id":"second","ceiling_microusd":"2000000","max_sends":2}]
    writeFile(m.path, $wire)
    withMockOpenAiEnv(srv):
      let prepared = prepareCampaign(m.path, tmp / "run")
      check prepared["cases"][1]["series"].getInt == 2
      for iteration in 0..1:
        let report = runCampaign(m.path, tmp / "run", CampaignSourceSha)
        check not report["ok"].getBool
        check caseRow(report, "a", "preflight")["qualified"].getBool
        check not caseRow(report, "a", "mission")["qualified"].getBool
        check caseRow(report, "a", "second")["qualified"].getBool
        check caseRow(report, "a", "second")["series_budget_after"]["sends_spent"].getInt == 2
        check caseRow(report, "a", "second")["budget_after"]["sends_spent"].getInt == 5
        check srv.requestCount() == 5

  test "a corrupt later slot refuses the whole schedule before even the first gate":
    for defect in ["position", "identity", "missing"]:
      let tmp = createTempDir("nf-schedule-integrity-", "")
      defer: removeDir(tmp)
      let srv = startMockOpenAiServer()
      defer: srv.stop()
      queueSuccess(srv)
      let m = manifest(tmp, %*[target("first", "fixture", srv.baseUrl())])
      let wire = m.value.copy()
      wire["scenario_rounds"] = %*["mission"]
      writeFile(m.path, $wire)
      withMockOpenAiEnv(srv):
        discard prepareCampaign(m.path, tmp / "run")
        let store = newSqliteRunStore(tmp / "run/state.sqlite")
        let envelope = store.getRunState("campaign:state")
        let rows = envelope["state"]["cases"]
        case defect
        of "position": rows[1]["schedule_position"] = %1
        of "identity": rows[1]["id"] = rows[0]["id"]
        else: rows.elems.setLen(1)
        store.putRunState("campaign:state", envelope)
        store.close()
        check safelyRefused(m.path, tmp / "run")
        check srv.requestCount() == 0

  test "one target prequalification cannot unlock a failed target of the same provider":
    let tmp = createTempDir("nf-campaign-target-gate-", "")
    defer: removeDir(tmp)
    let good = startMockOpenAiServer()
    defer: good.stop()
    let bad = startMockOpenAiServer()
    defer: bad.stop()
    queueSuccess(good, 2)
    bad.enqueue(ruleMatch(@[], "{\"steps\":[],\"steps\":[{}]}"))
    let m = manifest(tmp, %*[target("good", "model-a", good.baseUrl()),
                            target("bad", "model-b", bad.baseUrl())])
    withMockOpenAiEnv(good):
      let report = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check caseRow(report, "good", "preflight"){"status"}.getStr == "qualified"
      check caseRow(report, "bad", "preflight"){"status"}.getStr != "qualified"
      check caseRow(report, "bad", "mission"){"status"}.getStr in ["not_run", "blocked"]
      check bad.requestCount() == 1
      check good.requestCount() >= 2

  test "all scenarios consume one shared send ceiling":
    let tmp = createTempDir("nf-campaign-ceiling-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv, 2)
    let m = manifest(tmp, %*[target("limited", "fixture-budget", srv.baseUrl())], maxSends = 3)
    withMockOpenAiEnv(srv):
      let report = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check caseRow(report, "limited", "preflight"){"status"}.getStr == "qualified"
      check caseRow(report, "limited", "mission"){"status"}.getStr != "qualified"
      check srv.requestCount() == 3

  test "an interrupted started case becomes unknown without another provider call":
    let tmp = createTempDir("nf-campaign-started-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    let m = manifest(tmp, %*[target("first", "fixture-started", srv.baseUrl())])
    withMockOpenAiEnv(srv):
      discard prepareCampaign(m.path, tmp / "run")
      let store = newSqliteRunStore(tmp / "run/state.sqlite")
      let envelope = store.getRunState("campaign:state")
      envelope["state"]["cases"][0]["status"] = %"started"
      store.putRunState("campaign:state", envelope)
      store.close()
      let resumed = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check caseRow(resumed, "first", "preflight"){"status"}.getStr == "unknown"
      check srv.requestCount() == 0
      discard runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check srv.requestCount() == 0
      let preparedAgain = prepareCampaign(m.path, tmp / "run")
      check not preparedAgain{"ok"}.getBool
      check preparedAgain{"status"}.getStr == "unknown"
      check caseRow(preparedAgain, "first", "preflight"){"status"}.getStr == "unknown"
      check srv.requestCount() == 0

  test "strict missing prices refuse before the first send":
    let tmp = createTempDir("nf-campaign-prices-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    let selected = target("unpriced", "fixture-unpriced", srv.baseUrl())
    selected["local_only"] = %false
    let m = manifest(tmp, %*[selected])
    let catalog = tmp / "catalog.json"
    writeFile(catalog, $(%*{"schema": "nimfactory.provider-catalog/0.1",
      "generated_at": getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'"), "models": []}))
    m.value["catalog_path"] = %catalog
    writeFile(m.path, $m.value)
    withMockOpenAiEnv(srv):
      let prepared = prepareCampaign(m.path, tmp / "run")
      check not prepared{"ok"}.getBool
      check prepared{"admission_blockers"}.len == 1
      check prepared["admission_blockers"][0]["reason"].getStr.startsWith("price_unknown:")
      let report = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha,
                               allowPaid = true)
      check report{"status"}.getStr == "blocked"
      check srv.requestCount() == 0

  test "missing credentials remain a refusal before sending and cannot qualify a target":
    let tmp = createTempDir("nf-campaign-key-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    let selected = target("no-key", "fixture-no-key", srv.baseUrl())
    selected["provider"] = %"openai"
    selected["local_only"] = %false
    let m = manifest(tmp, %*[selected])
    let observed = getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    let expires = fromUnix(getTime().toUnix + 3600).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    let catalog = tmp / "catalog.json"
    writeFile(catalog, $(%*{"schema": "nimfactory.provider-catalog/0.1",
      "generated_at": observed, "models": [{"provider": "openai", "id": "fixture-no-key",
        "name": "Loopback fixture", "base_url": srv.baseUrl(),
        "source_url": srv.baseUrl() & "/models", "observed_at": observed, "expires_at": expires,
        "pricing": {"status": "known", "currency": "USD", "unit": "microusd_per_million_tokens",
          "input": "500000", "output": "1500000", "cached_input": "100000",
          "source_url": srv.baseUrl() & "/models", "observed_at": observed,
          "expires_at": expires, "method": "api_json"}}]}))
    m.value["catalog_path"] = %catalog
    writeFile(m.path, $m.value)
    withMockOpenAiEnv(srv):
      delEnv("OPENAI_API_KEY")
      let prepared = prepareCampaign(m.path, tmp / "run")
      check prepared{"admission_blockers"}.len == 0
      let report = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha,
                               allowPaid = true)
      check caseRow(report, "no-key", "preflight"){"status"}.getStr == "failed"
      check caseRow(report, "no-key", "mission"){"status"}.getStr in ["not_run", "blocked"]
      check srv.requestCount() == 0

  test "an independent failed oracle prevents qualification and the main phase":
    let tmp = createTempDir("nf-campaign-oracle-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv)
    let m = manifest(tmp, %*[target("first", "fixture-oracle", srv.baseUrl())], failOracle = true)
    withMockOpenAiEnv(srv):
      let report = runCampaign(m.path, tmp / "run", authorizeCandidate = CampaignSourceSha)
      check caseRow(report, "first", "preflight"){"status"}.getStr != "qualified"
      check caseRow(report, "first", "mission"){"status"}.getStr in ["not_run", "blocked"]
      check srv.requestCount() == 2
      let preparedAgain = prepareCampaign(m.path, tmp / "run")
      check not preparedAgain{"ok"}.getBool
      check caseRow(preparedAgain, "first", "preflight"){"status"}.getStr == "failed"
      check srv.requestCount() == 2

  test "a main oracle mutating an earlier qualified tree invalidates the final campaign without replay":
    let tmp = createTempDir("nf-campaign-cross-case-mutation-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv, 2)
    let m = manifest(tmp, %*[target("first", "fixture-cross-case", srv.baseUrl())])
    let mainOracle = tmp / "main_oracle.py"
    let runRoot = tmp / "run"
    writeFile(mainOracle, "import json, os, pathlib\n" &
      "tree = pathlib.Path(os.environ['NF_CANDIDATE_TREE'])\n" &
      "own_before = (tree / 'hello.py').read_bytes()\n" &
      "assert own_before == b'print(\"bonjour\")\\n'\n" &
      "summary = json.loads(pathlib.Path(" & $(%(runRoot / "summary.json")) & ").read_text())\n" &
      "prior = next(row for row in summary['cases'] if row['phase'] == 'prequal')\n" &
      "assert prior['qualified'] and prior['status'] == 'qualified'\n" &
      "previous_tree = pathlib.Path(prior['accepted_tree'])\n" &
      "assert previous_tree != tree\n" &
      "(previous_tree / 'hello.py').write_text('print(\"tampered previous tree\")\\n')\n" &
      "assert (tree / 'hello.py').read_bytes() == own_before\n" &
      "print('CAMPAIGN_ORACLE_PASS')\n")
    m.value["scenarios"][1]["oracle"]["oracle_ref"] = %mainOracle
    writeFile(m.path, $m.value)
    withMockOpenAiEnv(srv):
      let report = runCampaign(m.path, runRoot, authorizeCandidate = CampaignSourceSha)
      let previous = caseRow(report, "first", "preflight")
      let current = caseRow(report, "first", "mission")
      # Prove the fault happened: the later oracle succeeded on its own intact
      # tree after changing a different case which had already qualified.
      check srv.requestCount() == 4
      require previous{"accepted_tree"}.getStr.len > 0
      require current{"accepted_tree"}.getStr.len > 0
      check readFile(previous["accepted_tree"].getStr / "hello.py") ==
        "print(\"tampered previous tree\")\n"
      check readFile(current["accepted_tree"].getStr / "hello.py") == "print(\"bonjour\")\n"
      check current{"oracle", "status"}.getStr == "executed"
      check current{"oracle", "outcome"}.getStr == "pass"
      check not report{"ok"}.getBool
      check report{"status"}.getStr == "blocked"
      check report{"evidence_invalid"}.getBool
      check not previous{"qualified"}.getBool
      check previous{"status"}.getStr == "failed"
      check previous{"reason"}.getStr == "completed_campaign_evidence_changed_no_replay"
      check report["targets"][0]["prequalification"].getStr == "not_passed"
      let stored = readCampaignState(runRoot)["state"]
      check not stored{"ok"}.getBool
      check stored{"evidence_invalid"}.getBool
      check not caseRow(stored, "first", "preflight"){"qualified"}.getBool
      check stored["targets"][0]["prequalification"].getStr == "not_passed"
      let resumed = runCampaign(m.path, runRoot, authorizeCandidate = CampaignSourceSha)
      check resumed{"status"}.getStr == "blocked"
      check not resumed{"ok"}.getBool
      check not caseRow(resumed, "first", "preflight"){"qualified"}.getBool
      check resumed["targets"][0]["prequalification"].getStr == "not_passed"
      check resumed{"budget"} == report{"budget"}
      check srv.requestCount() == 4

  test "changing a completed physical trace blocks resume and preserves settled costs without sends":
    let tmp = createTempDir("nf-campaign-trace-mutation-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv)
    let m = manifest(tmp, %*[target("first", "fixture-trace", srv.baseUrl())], includeMain = false)
    let runRoot = tmp / "run"
    withMockOpenAiEnv(srv):
      let completed = runCampaign(m.path, runRoot, authorizeCandidate = CampaignSourceSha)
      let original = caseRow(completed, "first", "preflight")
      require completed{"ok"}.getBool
      require original{"qualified"}.getBool
      check original{"status"}.getStr == "qualified"
      check srv.requestCount() == 2
      var tracePath = ""
      for proof in original{"trace_files"}.getElems:
        if proof["path"].getStr.endsWith("/exchanges.jsonl"):
          tracePath = original["case_root"].getStr / "trace" / proof["path"].getStr
          break
      require tracePath.len > 0
      let originalBytes = readFile(tracePath)
      # Valid JSONL with changed bytes still violates the completed snapshot.
      writeFile(tracePath, originalBytes & "\n")
      check readFile(tracePath) != originalBytes
      for _ in 0..<2:
        let resumed = runCampaign(m.path, runRoot, authorizeCandidate = CampaignSourceSha)
        let changed = caseRow(resumed, "first", "preflight")
        check resumed{"status"}.getStr == "blocked"
        check not resumed{"ok"}.getBool
        check resumed{"evidence_invalid"}.getBool
        check changed{"status"}.getStr == "failed"
        check not changed{"qualified"}.getBool
        check changed{"reason"}.getStr == "completed_campaign_evidence_changed_no_replay"
        check resumed["targets"][0]["prequalification"].getStr == "not_passed"
        check resumed{"budget"} == completed{"budget"}
        check srv.requestCount() == 2
      let stored = readCampaignState(runRoot)["state"]
      check stored{"status"}.getStr == "blocked"
      check not caseRow(stored, "first", "preflight"){"qualified"}.getBool
      check stored["targets"][0]["prequalification"].getStr == "not_passed"
      check stored{"budget"} == completed{"budget"}
      check srv.requestCount() == 2

  test "changing a prepared configuration refuses resume without sends":
    let tmp = createTempDir("nf-campaign-drift-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    let m = manifest(tmp, %*[target("first", "fixture-before", srv.baseUrl())])
    withMockOpenAiEnv(srv):
      discard prepareCampaign(m.path, tmp / "run")
      m.value["targets"][0]["model"] = %"fixture-after"
      writeFile(m.path, $m.value)
      check safelyRefused(m.path, tmp / "run")
      check srv.requestCount() == 0

  test "execution requires authorization bound to the exact candidate":
    let tmp = createTempDir("nf-campaign-authorization-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    let m = manifest(tmp, %*[target("first", "fixture-auth", srv.baseUrl())])
    withMockOpenAiEnv(srv):
      for candidate in ["", repeat('e', 40)]:
        var refused = false
        try:
          let report = runCampaign(m.path, tmp / "run", authorizeCandidate = candidate)
          refused = report{"status"}.getStr notin ["completed", "qualified"]
        except CatchableError:
          refused = true
        check refused
        check srv.requestCount() == 0

  when defined(posix):
    test "a FIFO seed is refused without blocking on its content":
      let tmp = createTempDir("nf-campaign-fifo-", "")
      defer: removeDir(tmp)
      let srv = startMockOpenAiServer()
      defer: srv.stop()
      let m = manifest(tmp, %*[target("first", "fixture-fifo", srv.baseUrl())])
      let seed = tmp / "seed"
      createDir(seed)
      doAssert mkfifo((seed / "pipe").cstring, Mode(0o600)) == 0
      m.value["scenarios"][0]["seed_dir"] = %seed
      writeFile(m.path, $m.value)
      let child = startProcess(getAppFilename(), args = @["reject-preparation", m.path, tmp / "run"],
                               options = {poParentStreams})
      defer:
        if child.running:
          child.kill()
          discard child.waitForExit()
        child.close()
      check child.waitForExit(5000) == 0
      check srv.requestCount() == 0
