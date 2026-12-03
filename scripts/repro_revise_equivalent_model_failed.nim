## Anteriority reproducer (M10 Lot A — NOT a Lot A fix target).
## `equivalentRunKeepsAcceptedStep` in test_project_run_regressions.nim (~l.870)
## expects verdict=revise_equivalent but observes model_failed on current main.
##
## Cause (isolated 2026-12-03 on base 6b51132):
## 1) step helpers OK; 2) wire step → revisePlanPending (multi_proposal);
## 3) projectRun auto-revise with plan_v2 is ACCEPTED as plan_revised v3
##    because step criteria localization (file_exists → file_exists:…) diverges
##    planStepsFingerprint (known M9 Lot1 limit);
## 4) next step finds no mock rule → HTTP 500 → model_failed.
##
## Run (from repo root, Nim 2.4.x, vendors pinned):
##   nim c -r --hints:off --warnings:off --path:src \
##     --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src --path:tests \
##     scripts/repro_revise_equivalent_model_failed.nim

import std/[os, json, strutils, times]
import nimfactory/application/compose
import nimfactory/project/[pipeline, store, types]
import helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_ant_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

proc seedPlan(store, art, pid: string) =
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var ask = defaultProjectRequest()
    ask.storePath = store
    ask.projectId = pid
    ask.cwd = fix
    ask.objective = "Je veux pouvoir exporter mes tâches."
    ask.route = "api"
    ask.artifactDir = art
    doAssert projectAsk(ask).ok
    var rev = ask
    rev.refinement = "CSV sur stdout; garder list par défaut."
    doAssert projectRevise(rev).ok

block:
  let art = tmpPath("art")
  createDir(art)
  let storePath = tmpPath("store") & ".sqlite"
  seedPlan(storePath, art, "keep_run")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "step_multi_proposal.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_still_multi.json"))
  srv.enqueue(ruleFile(@[], inj / "plan_v2.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "keep_run"
    req.cwd = fix
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("first")
    let first = projectStep(req)
    echo "FIRST ok=", first.ok, " v=", first.verdict
    req.worktree = tmpPath("second")
    let rejected = projectStep(req)
    echo "REJECTED ok=", rejected.ok, " v=", rejected.verdict,
         " pending=", rejected.doc.revisePlanPending
    let stopped = projectRun(req)
    echo "STOPPED ok=", stopped.ok, " v=", stopped.verdict
    echo "EXPECTED=revise_equivalent OBSERVED=", stopped.verdict
    if not stopped.report.isNil and stopped.report.hasKey("interventions"):
      echo "interventions=", stopped.report{"interventions"}
    doAssert stopped.verdict == "model_failed",
             "anteriority drift: expected model_failed, got " & stopped.verdict
    echo "ANTERIORITY_CONFIRMED model_failed_not_revise_equivalent"
