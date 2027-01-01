## External probe. Uses native NimFactory modules at the SHA given in the driver.
import std/[json, os]
import nimfactory/contracts/[ids, checks, command_cases, planning]
import nimfactory/project/[objective_admission, tree_id]
import nimfactory/artifacts/store
import nimfactory/adapters/checks
let tree = getCurrentDir()
let runner = newCheckRunner(newDirectoryArtifactStore("/tmp/receipts"))
let raw = parseJson(paramStr(1))
let token = "command_case:" & $raw
let cc = parseCommandCase(token)
let obj = ObjectiveContract(checks: @[token])
let ad = admitObjectivePlan(%*{"steps":[], "final_criteria":[token]},obj,@[],tree,"D2","Implement the CLI.")
proc observe(spec: CheckSpec): JsonNode =
  let r = runner.runCheck(spec, tree, treeIdForDir(tree))
  %*{"status": $r.status, "outcome": $r.outcome, "exit": r.exitCode,
     "diagnostic": r.diagnostic, "tree": $r.treeRef, "observation": $r.observation}
var resultData = %*{"parsed": cc.ok, "code": cc.reasonCode, "reason": cc.reason,
    "admitted": ad.ok, "receipt": ad.receipt, "error": ad.err}
if cc.ok and ad.ok:
  resultData["typed_run"] = observe(cc.spec)
if paramCount() > 1:
  let actual = parseJson(paramStr(2)).to(seq[string])
  let spec = CheckSpec(schema: CheckSpecSchema, checkId: checkId("host-d2"), kind: ckCommand,
      cmd: actual, mandatory: true, timeoutMs: 10000,
      expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @[raw["stdout_exact"].getStr()]))
  resultData["trusted_host_run"] = observe(spec)
echo $resultData
