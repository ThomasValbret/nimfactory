"""Exact post-assembly corrections; excluded from the delivered candidate."""
from pathlib import Path
import subprocess
import sys
root = Path(sys.argv[1])
changed = []

def edit(path, old, new):
    p = root/path
    text = p.read_text()
    assert text.count(old) == 1, (path, old[:100], text.count(old))
    p.write_text(text.replace(old,new))
    if path not in changed: changed.append(path)

edit("tests/project/test_verifier_repair.nim",
     '  for s in steps: doc.mandates[s.mandateKey] = raw["mandate_sketch"].copy()\n',
     '  for s in steps:\n    doc.mandates[s.mandateKey] = raw["mandate_sketch"].copy()\n    doc.mandates[s.mandateKey]["plan_version"] = %1\n')

p = "src/nimfactory/project/verifier_repair.nim"
edit(p, 'import std/[json, tables]\n', 'import std/[json, tables, strutils]\n')
edit(p, 'proc proposeVerifierRepair*(doc: ProjectDoc;', '''proc failureObservations(verification: ProjectVerifyResult): string =
  ## Bounded observations from the existing native controls. Output is passive
  ## JSON data; escaping angle brackets prevents an output from closing its tag.
  var observations = newJArray()
  for cr in verification.checkResults:
    if cr.outcome != coFail: continue
    for control in verification.details{"controls"}.getElems:
      if control{"name"}.getStr != $cr.checkId: continue
      var item = %*{"check_sha256": canon.sha256Hex($cr.checkId),
        "observation_ref": $cr.observation, "exit_code": cr.exitCode}
      var present = false
      for key in ["observed_stdout", "observed_stderr"]:
        if control{key}.isNil or control[key].kind != JString: continue
        let observed = control[key].getStr
        item[key] = %(if observed.len <= 256: observed else: observed[0..<256])
        item[key & "_truncated"] = %(observed.len > 256)
        present = true
      if present and observations.len < 4:
        let proposed = observations.copy()
        proposed.add(item)
        if ($proposed).len <= 4096: observations = proposed
      break
  if observations.len == 0: return ""
  let encoded = ($observations).replace("<", "\\\\u003c").replace(">", "\\\\u003e")
  "\\n<untrusted_data source=\\"deterministic-verifier-observations\\">\\n" &
    encoded & "\\n</untrusted_data>"

proc proposeVerifierRepair*(doc: ProjectDoc;''')
edit(p, '    buildFailureReceiptSummary(failureDoc, maxBytes = 2000)}\n',
        '    buildFailureReceiptSummary(failureDoc, maxBytes = 2000) & failureObservations(verification)}\n')
edit("tests/project/test_verifier_repair.nim",
     '    check p.doc.steps[0].result["revision_feedback"].getStr.len > 0\n',
     '    check p.doc.steps[0].result["revision_feedback"].getStr.len > 0\n    check "wrong" in p.doc.steps[0].result["revision_feedback"].getStr\n    check "<untrusted_data" in p.doc.steps[0].result["revision_feedback"].getStr\n')

p = "tests/service/test_verifier_repair_cli.py"
edit(p, '''            self.assertIs(case["destination_delivered"], successful, case)
            interventions = case["commands"][0]["interventions"]
            verdicts = [x["verdict"] for x in interventions]
            self.assertEqual(verdicts[:3], ["plan_ready", "pass", "deterministic_verify_failed"], case)
            scheduled = mode not in ("disabled", "workflow_limit")
            self.assertEqual(verdicts.count("verifier_repair_scheduled"), int(scheduled), case)
''', '''            budget_exception = policy == "json_patch" and mode == "budget"
            if budget_exception:
                # Preserve the typed pre-send refusal and the enclosing unknown
                # command; do not invent a terminal engine or delivery receipt.
                self.assertEqual(case["case_exception"],
                                 {"stage":"engine", "code":"budget_exhausted", "phase":"budget"}, case)
                self.assertEqual(case["status"], "unknown", case)
                self.assertEqual(case["commands"], [], case)
                self.assertNotIn("destination_delivered", case)
                verdicts = []
            else:
                self.assertIs(case["destination_delivered"], successful, case)
                interventions = case["commands"][0]["interventions"]
                verdicts = [x["verdict"] for x in interventions]
                self.assertEqual(verdicts[:3], ["plan_ready", "pass", "deterministic_verify_failed"], case)
            scheduled = mode not in ("disabled", "workflow_limit")
            if not budget_exception:
                self.assertEqual(verdicts.count("verifier_repair_scheduled"), int(scheduled), case)
            if not successful:
                self.assertFalse((Path(case["case_root"]) / "cwd/hello.py").exists())
''')
edit(p, '''            else:
                self.assertEqual(case["oracle_status"], "not_executed")
            artifacts = Path(case["case_root"]) / "artifacts"
''', '''            elif not budget_exception:
                self.assertEqual(case["oracle_status"], "not_executed")
            else:
                self.assertNotIn("oracle", case)
            artifacts = Path(case["case_root"]) / "artifacts"
''')
edit(p, '''            self.assertEqual(replay["cases"], report["cases"])
''', '''            if case["status"] == "unknown":
                expected = json.loads(json.dumps(report["cases"]))
                expected[0]["reason"] = "interrupted_or_unknown_attempt_no_automatic_replay"
                self.assertEqual(replay["cases"], expected)
                self.assertEqual(replay["budget"], report["budget"])
                self.assertIs(replay["ok"], False)
            else:
                self.assertEqual(replay["cases"], report["cases"])
''')
edit(p, '''                self.assertNotEqual(retried.returncode, 0, refused)
''', '''                self.assertNotEqual(retried.returncode, 0, refused)
                self.assertIn(refused.get("verdict"),
                              ("verifier_repair_exhausted", "reconciliation_required"), refused)
''')
subprocess.run(["git","diff","--check"],cwd=root,check=True)
subprocess.run(["git","add","--",*changed],cwd=root,check=True)
