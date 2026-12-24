## A completed campaign must not regain budget by losing or rewinding its
## authoritative ledger. Real project engine, exclusively loopback HTTP.
import std/[json, os, strutils, tempfiles, unittest]
import nimfactory/application/campaign
import nimfactory/contracts/ports
import nimfactory/mission/provider
import ../helpers/mock_openai_server

type LedgerWitnessBroker = ref object of BrokerPort
  delegate: BrokerPort
  ledgerRoot: string
  oldState, oldJournal: string
  captured: bool

method quoteCost(b: LedgerWitnessBroker; binding: ModelBinding;
                 promptTokens, completionTokens: int; cachedTokens = 0): BrokerCostQuote =
  if not b.captured:
    # The engine requests this estimate before reserving its first send. Read
    # the real ledger without opening another authority or modifying its files.
    b.oldState = readFile(b.ledgerRoot / "state.json")
    b.oldJournal = readFile(b.ledgerRoot / "journal.ndjson")
    b.captured = true
  b.delegate.quoteCost(binding, promptTokens, completionTokens, cachedTokens)

method invoke(b: LedgerWitnessBroker; req: BrokerRequest): BrokerResponse =
  b.delegate.invoke(req)

proc scenario(id, phase, oracle: string): JsonNode =
  %*{"id": id, "phase": phase,
    "objective": "Créer hello.py qui affiche exactement bonjour",
    "coder_mode": "json_patch", "max_steps": 6, "max_agent_iterations": 8,
    "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "independent-result",
      "kind": "oracle", "oracle_ref": oracle, "mandatory": true, "timeout_ms": 5000,
      "expect": {"has_exit_code": true, "exit_code": 0,
                 "stdout_contains": ["CAMPAIGN_ORACLE_PASS"]}}}

proc manifest(root, baseUrl: string): string =
  let oracle = root / "oracle.py"
  writeFile(oracle, "import os, pathlib\n" &
    "tree = pathlib.Path(os.environ['NF_CANDIDATE_TREE'])\n" &
    "assert (tree / 'hello.py').read_text() == 'print(\"bonjour\")\\n'\n" &
    "print('CAMPAIGN_ORACLE_PASS')\n")
  let spec = %*{"schema": "nimfactory.campaign/0.1", "id": "ledger-resume-fixture",
    "candidate_sha": CampaignSourceSha,
    "budget": {"ceiling_microusd": "10000000", "max_sends": 4},
    "targets": [{"id": "local", "provider": "lmstudio", "model": "fixture-ledger",
                 "base_url": baseUrl, "generation": {}, "local_only": true}],
    "scenarios": [scenario("preflight", "prequal", oracle), scenario("mission", "main", oracle)]}
  result = root / "campaign.json"
  writeFile(result, $spec)

proc queueSuccess(srv: MockOpenAiServer) =
  for _ in 0..<2:
    srv.enqueue(ruleMatch(@[], readFile("tests/fixtures/mock_llm/objective_contract_plan.json")))
    srv.enqueue(ruleMatch(@[], readFile("fixtures/hello_empty/inject/step_hello.json")))

proc assertCompleted(report: JsonNode) =
  doAssert report{"ok"}.getBool, $report
  doAssert report{"cases"}.len == 2
  for row in report["cases"]:
    doAssert row{"status"}.getStr == "qualified", $row

proc resumeRefused(manifestPath, root: string): bool =
  try:
    let report = runCampaign(manifestPath, root, authorizeCandidate = CampaignSourceSha)
    result = not report{"ok"}.getBool and report{"status"}.getStr == "blocked"
  except CatchableError as e:
    result = "budget" in e.msg.toLowerAscii or "ledger" in e.msg.toLowerAscii

suite "campaign ledger continuity across commands":
  test "deleting an exhausted ledger refuses resume without recreating it or sending":
    let tmp = createTempDir("nf-campaign-ledger-missing-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv)
    let manifestPath = manifest(tmp, srv.baseUrl())
    let root = tmp / "run"
    withMockOpenAiEnv(srv):
      assertCompleted(runCampaign(manifestPath, root, authorizeCandidate = CampaignSourceSha))
      check srv.requestCount() == 4
      let ledgerRoot = root / "budget.ledger"
      require dirExists(ledgerRoot)
      removeDir(ledgerRoot)
      check resumeRefused(manifestPath, root)
      check not dirExists(ledgerRoot)
      check srv.requestCount() == 4

  test "restoring both old ledger files refuses resume without sending or overwriting them":
    let tmp = createTempDir("nf-campaign-ledger-rewind-", "")
    defer: removeDir(tmp)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    queueSuccess(srv)
    let manifestPath = manifest(tmp, srv.baseUrl())
    let root = tmp / "run"
    let ledgerRoot = root / "budget.ledger"
    let original = getDefaultBroker()
    doAssert not original.isNil
    let witness = LedgerWitnessBroker(delegate: original, ledgerRoot: ledgerRoot)
    registerDefaultBroker(witness)
    defer: registerDefaultBroker(original)
    withMockOpenAiEnv(srv):
      assertCompleted(runCampaign(manifestPath, root, authorizeCandidate = CampaignSourceSha))
      check srv.requestCount() == 4
      require witness.captured
      check parseJson(witness.oldState){"reservations"}.len == 0
      check readFile(ledgerRoot / "state.json") != witness.oldState
      check readFile(ledgerRoot / "journal.ndjson") != witness.oldJournal
      writeFile(ledgerRoot / "state.json", witness.oldState)
      writeFile(ledgerRoot / "journal.ndjson", witness.oldJournal)
      check resumeRefused(manifestPath, root)
      check srv.requestCount() == 4
      check readFile(ledgerRoot / "state.json") == witness.oldState
      check readFile(ledgerRoot / "journal.ndjson") == witness.oldJournal
