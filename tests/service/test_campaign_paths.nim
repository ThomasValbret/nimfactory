## Snapshot destination checks must reject redirection before creating files.
## The broker is a local spy; neither test can send an HTTP request.
import std/[json, os, tempfiles, unittest]
import nimfactory/application/campaign
import nimfactory/contracts/ports
import nimfactory/mission/provider

type NoSendBroker = ref object of BrokerPort
  calls: int

method quoteCost(b: NoSendBroker; binding: ModelBinding; input, output: int;
                 cachedTokens = 0): BrokerCostQuote =
  BrokerCostQuote(costKnown: true, costMicroUsd: "0", accountingKind: "reported")

method invoke(b: NoSendBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  BrokerResponse(ok: false, status: "unknown", costKnown: false)

template checkSnapshotRedirection(operation: string) =
  let tmp = createTempDir("nf-campaign-path-", "")
  defer: removeDir(tmp)
  let originalBroker = getDefaultBroker()
  let spy = NoSendBroker()
  registerDefaultBroker(spy)
  defer: registerDefaultBroker(originalBroker)
  let root = tmp / "campaign"
  let seed = tmp / "seed"
  let outside = tmp / "outside"
  createDir(seed / "intermediate/child")
  createDir(outside)
  writeFile(seed / "intermediate/child/a", "unchanged seed content\n")
  let oracle = tmp / "oracle.py"
  writeFile(oracle, "print('ORACLE_PASS')\n")
  let manifestPath = tmp / "campaign.json"
  writeFile(manifestPath, $(%*{"schema": "nimfactory.campaign/0.1",
    "id": "path-redirection", "candidate_sha": CampaignSourceSha,
    "budget": {"ceiling_microusd": "0", "max_sends": 1},
    "targets": [{"id": "local-fixture", "provider": "lmstudio", "model": "fixture",
      "base_url": "http://127.0.0.1:23456/v1", "local_only": true}],
    "scenarios": [{"id": "preflight", "phase": "prequal", "objective": "Check the copied seed",
      "seed_dir": seed, "coder_mode": "json_patch", "max_steps": 1,
      "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "outside-oracle",
        "kind": "oracle", "oracle_ref": oracle, "mandatory": true, "timeout_ms": 1000,
        "expect": {"has_exit_code": true, "exit_code": 0,
          "stdout_contains": ["ORACLE_PASS"]}}}]}))
  let prepared = prepareCampaign(manifestPath, root)
  check prepared{"ok"}.getBool
  check spy.calls == 0
  let intermediate = root / "inputs/seed-preflight/intermediate"
  check fileExists(intermediate / "child/a")
  removeDir(intermediate)
  createSymlink(outside, intermediate)
  expect CatchableError:
    if operation == "prepare":
      discard prepareCampaign(manifestPath, root)
    else:
      discard runCampaign(manifestPath, root, authorizeCandidate = CampaignSourceSha)
  check not fileExists(outside / "child/a")
  check not dirExists(outside / "child")
  check spy.calls == 0

suite "campaign snapshot path redirection":
  test "prepare refuses a symlink ancestor without writing outside its snapshot":
    checkSnapshotRedirection("prepare")

  test "run refuses a symlink ancestor before writing or invoking a provider":
    checkSnapshotRedirection("run")
