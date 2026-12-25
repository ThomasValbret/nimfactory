## Durable campaign identity and exclusive controller ownership, entirely offline.
import std/[json, os, osproc, strutils, tempfiles, times, unittest]
import nimfactory/application/campaign_state
import nimfactory/contracts/[ports, errors]

proc identity(): JsonNode =
  %*{"campaign_id": "fixture", "fingerprint": repeat('a', 64),
     "candidate_sha": repeat('b', 40), "binary_sha256": repeat('c', 64)}

if paramCount() == 3 and paramStr(1) == "hold":
  let session = openCampaignSession(paramStr(2), identity(), %*{"status": "prepared"})
  saveCampaignState(session, %*{"status": "running", "case": "started", "sends": 1})
  writeFile(paramStr(3), "ready")
  while true: sleep(100)
  quit(0)

suite "campaign state and process exclusion":
  test "state, root and exact identity survive reopening without reclassification":
    let tmp = createTempDir("nf-campaign-state-", "")
    defer: removeDir(tmp)
    var initial = %*{"status": "prepared", "cases": []}
    let session = openCampaignSession(tmp / "run", identity(), initial)
    check session.root == expandFilename(tmp / "run")
    check session.store.storagePath == session.root / "state.sqlite"
    check session.store.hasRun("campaign:state")
    let durable = session.store.getRunState("campaign:state")
    check durable["root"].getStr == session.root
    check durable["identity"] == identity()
    check durable["state"] == initial
    initial["status"] = %"caller_changed"
    check session.state["status"].getStr == "prepared"
    let changed = %*{"status": "unknown", "cases": [{"id": "case-1", "status": "started"}]}
    saveCampaignState(session, changed)
    changed["status"] = %"caller_changed"
    check session.state["status"].getStr == "unknown"
    closeCampaignSession(session)
    closeCampaignSession(session)
    expect FactoryError:
      saveCampaignState(session, %*{"status": "prepared"})
    let reopened = openCampaignSession(tmp / "run", identity(), %*{"status": "reset"})
    check reopened.state["status"].getStr == "unknown"
    check reopened.state["cases"][0]["status"].getStr == "started"
    closeCampaignSession(reopened)

  test "identity drift cannot reset an existing campaign and failed open releases lock":
    let tmp = createTempDir("nf-campaign-drift-", "")
    defer: removeDir(tmp)
    let session = openCampaignSession(tmp / "run", identity(), %*{"sends": 2})
    closeCampaignSession(session)
    var other = identity()
    other["candidate_sha"] = %repeat('d', 40)
    expect FactoryError:
      discard openCampaignSession(tmp / "run", other, %*{"sends": 0})
    other = identity()
    other["campaign_id"] = %"another"
    expect FactoryError:
      discard openCampaignSession(tmp / "run", other, %*{"sends": 0})
    let resumed = openCampaignSession(tmp / "run", identity(), newJObject())
    check resumed.state["sends"].getInt == 2
    closeCampaignSession(resumed)

  test "copied database is rejected at a different physical root":
    let tmp = createTempDir("nf-campaign-relocation-", "")
    defer: removeDir(tmp)
    let session = openCampaignSession(tmp / "original", identity(), %*{"sends": 1})
    closeCampaignSession(session)
    createDir(tmp / "relocated")
    copyFile(tmp / "original/state.sqlite", tmp / "relocated/state.sqlite")
    expect FactoryError:
      discard openCampaignSession(tmp / "relocated", identity(), newJObject())

  test "invalid state and an uninitialized journal cannot be silently reset":
    let tmp = createTempDir("nf-campaign-invalid-", "")
    defer: removeDir(tmp)
    expect FactoryError:
      discard openCampaignSession(tmp / "invalid", identity(), newJArray())
    let session = openCampaignSession(tmp / "run", identity(), %*{"status": "prepared"})
    expect FactoryError:
      saveCampaignState(session, newJArray())
    check session.state["status"].getStr == "prepared"
    session.store.putRunState("campaign:state", newJObject())
    closeCampaignSession(session)
    expect FactoryError:
      discard openCampaignSession(tmp / "run", identity(), %*{"status": "reset"})

  test "inspection reads the full durable envelope while the controller owns the campaign":
    let tmp = createTempDir("nf-campaign-inspect-", "")
    defer: removeDir(tmp)
    let session = openCampaignSession(tmp / "run", identity(), %*{"status": "prepared"})
    defer: closeCampaignSession(session)
    saveCampaignState(session, %*{"status": "running", "case": "started", "sends": 1})
    let before = session.store.getRunState(CampaignRunId)
    let inspected = readCampaignState(tmp / "run")
    check inspected == before
    check inspected["identity"] == identity()
    check inspected["root"].getStr == expandFilename(tmp / "run")
    check inspected["revision"].getInt == 1
    check inspected["state"]["case"].getStr == "started"
    check session.store.getRunState(CampaignRunId) == before
    inspected["state"]["sends"] = %0
    check readCampaignState(tmp / "run")["state"]["sends"].getInt == 1

  test "inspection never creates a campaign, journal or controller lock":
    let tmp = createTempDir("nf-campaign-inspect-empty-", "")
    defer: removeDir(tmp)
    expect FactoryError:
      discard readCampaignState(tmp / "missing")
    check not dirExists(tmp / "missing")
    createDir(tmp / "empty")
    expect FactoryError:
      discard readCampaignState(tmp / "empty")
    check not fileExists(tmp / "empty/state.sqlite")
    check not fileExists(tmp / "empty/campaign.lock")
    let session = openCampaignSession(tmp / "run", identity(), %*{"status": "unknown"})
    closeCampaignSession(session)
    removeFile(tmp / "run/campaign.lock")
    check readCampaignState(tmp / "run")["state"]["status"].getStr == "unknown"
    check not fileExists(tmp / "run/campaign.lock")

  test "inspection rejects relocated roots and malformed durable envelopes":
    let tmp = createTempDir("nf-campaign-inspect-invalid-", "")
    defer: removeDir(tmp)
    let session = openCampaignSession(tmp / "original", identity(), %*{"status": "prepared"})
    closeCampaignSession(session)
    createDir(tmp / "relocated")
    copyFile(tmp / "original/state.sqlite", tmp / "relocated/state.sqlite")
    expect FactoryError:
      discard readCampaignState(tmp / "relocated")
    let reopened = openCampaignSession(tmp / "original", identity(), newJObject())
    reopened.store.putRunState(CampaignRunId, newJObject())
    expect FactoryError:
      discard readCampaignState(tmp / "original")
    closeCampaignSession(reopened)

  when defined(posix):
    test "another process and symlink alias are excluded; kill releases lock without replay":
      let tmp = createTempDir("nf-campaign-process-", "")
      defer: removeDir(tmp)
      let root = tmp / "run"
      let ready = tmp / "ready"
      let child = startProcess(getAppFilename(), args = @["hold", root, ready],
                               options = {poParentStreams})
      defer:
        if child.running:
          child.kill()
          discard child.waitForExit()
        child.close()
      let deadline = epochTime() + 10.0
      while not fileExists(ready) and child.running and epochTime() < deadline:
        sleep(10)
      doAssert fileExists(ready), "child failed to acquire campaign lock"
      expect FactoryError:
        discard openCampaignSession(root, identity(), newJObject())
      createSymlink(root, tmp / "alias")
      expect FactoryError:
        discard openCampaignSession(tmp / "alias", identity(), newJObject())
      child.kill()
      discard child.waitForExit()
      let resumed = openCampaignSession(tmp / "alias", identity(), newJObject())
      check resumed.root == expandFilename(root)
      check resumed.state["status"].getStr == "running"
      check resumed.state["case"].getStr == "started"
      check resumed.state["sends"].getInt == 1
      check readCampaignState(tmp / "alias")["root"].getStr == resumed.root
      closeCampaignSession(resumed)

    test "a symlink lock file is refused before opening the journal":
      let tmp = createTempDir("nf-campaign-lock-link-", "")
      defer: removeDir(tmp)
      createDir(tmp / "run")
      writeFile(tmp / "other", "not a lock")
      createSymlink(tmp / "other", tmp / "run/campaign.lock")
      expect FactoryError:
        discard openCampaignSession(tmp / "run", identity(), newJObject())
      check not fileExists(tmp / "run/state.sqlite")
