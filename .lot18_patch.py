"""One-shot, exact-anchor patch for the reviewed lot-18 base; not shipped."""
from pathlib import Path
import subprocess

BASE = '19d37b1c1ebc03d3e4d320fb3a5f828809d4aa26'
changed = []
def edit(path, old, new):
    p = Path(path)
    text = p.read_text()
    if text.count(old) != 1:
        raise RuntimeError(f'{path}: expected exactly one anchor, found {text.count(old)}')
    p.write_text(text.replace(old, new, 1))
    if path not in changed: changed.append(path)
def add(path, text):
    p = Path(path)
    if p.exists(): raise RuntimeError(f'already exists: {path}')
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)
    changed.append(path)

sources = ['src/nimfactory/contracts/command_cases.nim', 'src/nimfactory/project/plan_context.nim',
           'src/nimfactory/project/pipeline.nim', 'scripts/qa/omnitest_campaign.py',
           'scripts/test_campaigns.sh', 'tests/service/test_campaign_cli.py']
subprocess.run(['git', 'diff', '--exit-code', BASE, '--', *sources], check=True)

edit(sources[0], '''          if argv.len == 6 and argv[3] == "discover" and argv[4] == "-s" and safeRelativeCasePath(argv[5]):
            result.requiredDirs.add(argv[5])
          elif argv.len >= 4:
            for i in 3..<argv.len:
              if not safeRelativeCasePath(argv[i]) or not argv[i].endsWith(".py") or argv[i].startsWith("-"):
                reject("unittest_target", "unittest requires relative .py tests or discover -s directory")
              result.requiredFiles.add(argv[i])
          else:
            reject("unittest_target", "unittest requires explicit local tests")''', '''          # Keep argv unchanged. Resolve only explicit local module selectors;
          # the executor must still attest every required file/directory.
          var targets: seq[string]
          var verbosity = ""
          for i in 3..<argv.len:
            if argv[i] in ["-v", "-q"]:
              if verbosity.len > 0:
                reject("unittest_target", "unittest accepts at most one verbosity flag")
              verbosity = argv[i]
            else:
              targets.add(argv[i])
          if targets.len == 3 and targets[0] == "discover" and
              targets[1] == "-s" and safeRelativeCasePath(targets[2]) and
              not targets[2].startsWith("-"):
            result.requiredDirs.add(targets[2])
          elif targets.len > 0:
            for target in targets:
              var path = target
              if not target.endsWith(".py"):
                if target == "discover" or not safeModule(target):
                  reject("unittest_target", "unittest requires explicit local files or modules")
                path = target.replace('.', '/') & ".py"
              if not safeRelativeCasePath(path) or path.startsWith("-"):
                reject("unittest_target", "unittest target must stay inside the candidate")
              if path notin result.requiredFiles: result.requiredFiles.add(path)
          else:
            reject("unittest_target", "unittest requires explicit local tests")''')
edit(sources[0], 'Pour unittest, utilise des fichiers .py relatifs explicites ou discover -s répertoire.',
'''Pour unittest, utilise des fichiers .py relatifs explicites, des modules locaux
(test_tool ou tests.test_tool, résolus vers test_tool.py ou tests/test_tool.py),
ou discover -s répertoire. Un seul -v ou -q facultatif ; aucun autre flag.
Les sélecteurs de classe/méthode ne sont pas pris en charge : cite le module entier.''')
edit(sources[1], ' "assigned_role":"coder","execution_mode":"json_patch","postconditions":["@check:c1","@check:c2"]}]}',
                    ' "assigned_role":"coder","postconditions":["@check:c1","@check:c2"]}]}')
edit(sources[1], 'Rôle coder/implementer pour écrire ; verifier + deterministic_verify pour vérifier sans écrire',
'''Pour un codeur, omets execution_mode sauf nécessité explicite : l'hôte applique
la politique d'exécution choisie par l'opérateur. N'imite pas un mode d'un exemple.
Rôle coder/implementer pour écrire ; verifier + deterministic_verify pour vérifier sans écrire''')
edit(sources[2], '''    var tooledApplied = false
    var tooledOutcome = CoderStepOutcome()''', '''    let selectedRoute = if suppliedFirst: "supplied_candidate"
      elif historicalFirst: "historical_replay"
      elif useTooledCoder: "tooled" else: "json_patch"
    var enteredRoute = "not_entered"
    defer:
      # An entered writer is not evidence of a provider send or a file effect.
      # Keep the broker/effect receipts as the sole authorities for those facts.
      if not result.report.isNil and result.report.kind == JObject:
        result.report["execution_route"] = %*{"selected":selectedRoute, "entered":enteredRoute}
    var tooledApplied = false
    var tooledOutcome = CoderStepOutcome()''')
edit(sources[2], '''    if suppliedFirst:
      result.provider.route = "supplied_candidate"
    elif historicalFirst:
      let rawReplay =''', '''    if suppliedFirst:
      enteredRoute = "supplied_candidate"
      result.provider.route = "supplied_candidate"
    elif historicalFirst:
      enteredRoute = "historical_replay"
      let rawReplay =''')
edit(sources[2], '''      tooledOutcome = runTooledCoderStep(
        tooledReq, doc, step, mandate, sourceRoot, resumeKind = resumeKind)''', '''      enteredRoute = "tooled"
      tooledOutcome = runTooledCoderStep(
        tooledReq, doc, step, mandate, sourceRoot, resumeKind = resumeKind)''')
edit(sources[2], '''      result.provider = invokeProjectModel(req, ctx.systemPrompt, ctx.userPrompt,
                                           role = implementerRole, profileId = "direct")''', '''      enteredRoute = "json_patch"
      result.provider = invokeProjectModel(req, ctx.systemPrompt, ctx.userPrompt,
                                           role = implementerRole, profileId = "direct")''')
edit(sources[2], '''        result.report["lease_conflict"] = %true
        result.report["execution_mode"] = %"tooled"
        result.report["tooled_coder_invoked"] = %true''', '''        result.report["lease_conflict"] = %true
        result.report["execution_mode"] = %"tooled"
        result.report["tooled_coder_invoked"] = %false''')
edit(sources[2], '''  if r.report{"adaptive_transition"}.getStr == "tooled_to_json_patch":''', '''  for field in ["selected", "entered"]:
    let mode = r.report{"execution_route", field}.getStr
    if mode in ["tooled", "json_patch", "historical_replay", "supplied_candidate", "not_entered"]:
      result["execution_" & field] = %mode
  if r.report{"adaptive_transition"}.getStr == "tooled_to_json_patch":''')
edit(sources[3], '''            "adaptive_transition":{"tooled_to_json_patch"},''', '''            "execution_selected":{"tooled","json_patch","historical_replay","supplied_candidate","not_entered"},
            "execution_entered":{"tooled","json_patch","historical_replay","supplied_candidate","not_entered"},
            "adaptive_transition":{"tooled_to_json_patch"},''')

p = Path(sources[5]); text = p.read_text()
start = text.index('    def test_adaptive_known_no_write_switches_to_patch_and_replays(self):')
end = text.index('\n    def ', start + 5)
original = text[start:end]
needle = '            self.assertEqual(case["metrics"]["physical_exchanges"],4)'
assert original.count(needle) == 1
assertions = '''            routes = [x.get("diagnostic", {}) for x in case["commands"][0]["interventions"]
                      if x.get("diagnostic", {}).get("execution_entered") in ("tooled", "json_patch")]
            self.assertEqual([x["execution_selected"] for x in routes], ["tooled", "json_patch"])
            self.assertEqual([x["execution_entered"] for x in routes], ["tooled", "json_patch"])
'''
updated = original.replace(needle, assertions + needle)
implicit = updated.replace('test_adaptive_known_no_write_switches_to_patch_and_replays',
                           'test_adaptive_implicit_writer_switches_to_patch_and_replays', 1)
implicit = implicit.replace('step.update(target_files=["hello.py"],execution_mode="tooled",assigned_role="implementer")',
                            'step.update(target_files=["hello.py"],assigned_role="implementer")\n        step.pop("execution_mode", None)', 1)
assert implicit != updated
p.write_text(text[:start] + updated + '\n' + implicit + text[end:]); changed.append(sources[5])

add('tests/f0/test_unittest_selectors.nim', '''import std/[json, unittest]
import nimfactory/contracts/command_cases

proc probe(args: seq[string]): CommandCase =
  parseCommandCase(CommandCasePrefix & $(%*{"schema":CommandCaseSchema,
    "argv":args,"exit_code":0,"timeout_ms":5000}))

suite "local unittest selectors":
  test "explicit local module and verbosity retain exact argv":
    for args in [@["python3","-m","unittest","test_tool"],
                 @["python3","-m","unittest","-v","test_tool"],
                 @["python3","-m","unittest","test_tool","-q"]]:
      let parsed = probe(args)
      check parsed.ok
      check parsed.requiredFiles == @["test_tool.py"]
      check parsed.spec.cmd == args
      check not parsed.behavioral
  test "nested modules, files and discover remain local":
    check probe(@["python3","-m","unittest","tests.test_tool"]).requiredFiles == @["tests/test_tool.py"]
    check probe(@["python3","-m","unittest","tests/test_tool.py"]).requiredFiles == @["tests/test_tool.py"]
    let discovery = probe(@["python3","-m","unittest","discover","-s","tests","-v"])
    check discovery.ok
    check discovery.requiredDirs == @["tests"]
  test "ambiguous or unsafe targets still fail closed":
    for target in ["../test_tool.py","/tmp/test.py","tests..test_tool",".test_tool", "tests/test_tool", "-k", "--help", "discover", "inject.test_tool"]:
      check not probe(@["python3","-m","unittest",target]).ok
    check not probe(@["python3","-m","unittest","-v"]).ok
    check not probe(@["python3","-m","unittest","-v","-q","test_tool"]).ok
    check not probe(@["python3","-m","unittest","discover","-s","../tests"]).ok
    check not probe(@["python3","-c","pass"]).ok
    check not probe(@["pytest","test_tool.py"]).ok
''')
add('tests/project/test_execution_routes.nim', '''import std/[json, unittest]
import nimfactory/project/[pipeline, types]

suite "execution route evidence":
  test "adaptive preserves explicit choices and deterministic controls":
    var s = ProjectStep(id:"s", assignedRole:"implementer")
    check stepUsesNativeCoder(s, newJObject(), "adaptive")
    s.executionMode = "json_patch"
    check not stepUsesNativeCoder(s, newJObject(), "adaptive")
    check stepUsesNativeCoder(s, newJObject(), "tooled")
    s.executionMode = "deterministic_verify"
    check not stepUsesNativeCoder(s, newJObject(), "tooled")
  test "diagnostic exposes only attested closed route fields":
    var r = ProjectReport(report: %*{"execution_route":{"selected":"tooled","entered":"not_entered"}})
    let d = interventionDiagnostic(r)
    check d["execution_selected"].getStr == "tooled"
    check d["execution_entered"].getStr == "not_entered"
    r.report = %*{"execution_route":{"selected":"private path","entered":"private model"}}
    let hidden = interventionDiagnostic(r)
    check not hidden.hasKey("execution_selected")
    check not hidden.hasKey("execution_entered")
    r.report = newJObject()
    check not interventionDiagnostic(r).hasKey("execution_entered")
''')
edit(sources[4], '  tests/f0/test_command_case_guidance.nim\n',
     '  tests/f0/test_command_case_guidance.nim\n  tests/f0/test_unittest_selectors.nim\n  tests/project/test_execution_routes.nim\n')
print('LOT18_CHANGED=' + ','.join(changed))
subprocess.run(['git', 'diff', '--check'], check=True)
subprocess.run(['git', 'add', '--', *changed], check=True)
