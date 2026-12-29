## M12-R2a: typed command-case token in existing string-valued criteria.
## No execution, filesystem, provider or shell dependency in this contract.
import std/[json, strutils]
import ./[checks, ids, validate, canonical]

const
  CommandCasePrefix* = "command_case:"
  CommandCaseSchema* = "nimfactory.command-case/0.1"
  CommandCaseFields* = ["schema", "argv", "exit_code", "timeout_ms",
    "stdout_exact", "stderr_exact", "stdout_json", "stdout_contains", "stderr_contains",
    "fixture_paths", "compile_timeout_ms", "fixture_inputs", "stdin_text"]
  # Only these fixed labels may leave private evidence. An arbitrary key
  # could contain model text or a secret and is classified as "other".
  UnknownCaseFieldLabels* = ["kind","type","name","id","description","check_id","mandatory","args","command","cmd","expect","expected","expected_output","expected_stdout","expected_stderr","expected_exit_code","stdin","stdin_json","input","stdout","stderr","timeout","timeout_seconds","cwd","working_dir","env","assertions","exit_code_not","exit_code_nonzero","nonzero_exit","expected_files","output","check_type","test","case","label","title","reason","exit_status"]

type CommandCase* = object
  ok*: bool
  reason*: string
  reasonCode*: string ## Stable host diagnostic; never a model value.
  reasonField*: string ## Allowlisted label or "other", not arbitrary field text.
  spec*: CheckSpec
  payload*: JsonNode
  requiredFiles*, requiredDirs*, moduleAlternatives*: seq[string]
  behavioral*: bool
  compiler*: string
  compileTimeoutMs*: int64
  runtimeArgStart*: int


# Keep these compact examples executable by the real case codec. They are
# illustrations of transport shape, never mission-specific expected answers.
const
  PlannerCaseJsonExample* = """{"argv":["python3","convert.py"],"exit_code":0,"stdin_text":"{\"value\":2}\n","stdout_json":{"converted":4}}"""
  PlannerCaseErrorExample* = """{"argv":["python3","convert.py","--bad"],"exit_code":2,"stdout_exact":""}"""
  PlannerCaseContainsExample* = """{"argv":["python3","tool.py","--help"],"exit_code":0,"stdout_contains":["Usage:"]}"""
  PlannerCaseUnittestExample* = """{"argv":["python3","-m","unittest","tests/test_tool.py"],"exit_code":0}"""
  CommandCasePlannerGuide* = """
Forme exacte d'un objet command_case (schema et timeout_ms ajoutés par l'hôte si omis).
argv = tableau de 2..32 chaînes, même les nombres et options. Exécutables : python/python3,
node, nim, go. Python : entrée .py relative ou -m module ; pas -c, -B, shell, pipe,
redirection, pytest ni flags du compilateur. Options de l'application après l'entrée.
exit_code = entier exact 0..125 (pour un rejet, choisis et impose au codeur un code non nul précis).
stdout_exact/stderr_exact = chaînes exactes, LF compris ; vide possible.
stdout_json = valeur JSON attendue, pas sa sérialisation en chaîne ; une seule ligne.
Ne combine jamais stdout_json et stdout_exact. stdout_contains/stderr_contains = tableaux
non vides de 1..16 chaînes non vides, jamais une chaîne seule.
stdin_text = chaîne de 8192 octets max ; sérialise les objets/listes JSON dans cette chaîne.
fixture_inputs = objet 1..8 noms simples vers des chaînes, chaque nom utilisé par
@fixture:nom dans argv ; fixture_paths = tableau de chemins candidats relatifs déjà dans argv.
timeout_ms (et compile_timeout_ms seulement Nim/Go) = entier 1..60000.
Seuls les champs de cette liste fermée sont autorisés :
""" & CommandCaseFields.join(", ") & """
Le nom du contrôle est la clé du catalogue, pas un champ de son objet.
Exemples de forme, adapter aux exigences réelles :
""" & PlannerCaseJsonExample & "\n" & PlannerCaseErrorExample & "\n" &
    PlannerCaseContainsExample & "\n" & PlannerCaseUnittestExample & """
Pour unittest, utilise des fichiers .py relatifs explicites, des modules locaux
(test_tool ou tests.test_tool, résolus vers test_tool.py ou tests/test_tool.py),
ou discover -s répertoire. Un seul -v ou -q facultatif ; aucun autre flag.
Avec discovery, discover doit suivre immédiatement unittest, avant les options.
Les sélecteurs de classe/méthode ne sont pas pris en charge : cite le module entier.
Un simple exit_code=0 n'est qu'un test de fumée. Déclare aussi des cas comportementaux
discriminants avec attentes exactes, distinctes pour les différentes entrées.
"""

const CaseFixturePrefix* = "@fixture:"
const MaxCaseInputBytes* = 8192

proc isCommandCase*(token: string): bool =
  token.strip().toLowerAscii.startsWith(CommandCasePrefix)

proc safeRelativeCasePath*(path: string): bool =
  if path.len == 0 or path != path.strip() or path.startsWith("/") or
     '\\' in path or ':' in path or '\0' in path: return false
  for seg in path.split('/'):
    if seg in ["", ".", "..", ".git", ".nimfactory", "inject", "nimcache",
               "__pycache__", "build"]: return false
  true

proc safeModule(moduleName: string): bool =
  for part in moduleName.split('.'):
    if part.len == 0 or part[0] notin {'a'..'z','A'..'Z','_'}: return false
    for ch in part:
      if ch notin {'a'..'z','A'..'Z','0'..'9','_'}: return false
  true

proc literalArg(arg: string): bool =
  if arg.len > 4096 or '\0' in arg or arg in ["$NF_CANDIDATE_TREE", "{candidate_tree}"]:
    return false
  # Refuse obvious host path arguments, including option=value spellings.
  # This is argv admission, not an OS filesystem sandbox.
  for part in arg.split('='):
    if part.startsWith("/") or part.startsWith("\\") or
       (part.len >= 2 and part[1] == ':') or
       ".." in part.replace('\\', '/').split('/'): return false
  true

proc parseCommandCase*(token: string): CommandCase =
  template reject(code, message: string) =
    result.reasonCode = code
    raise newException(ValueError, message)
  try:
    if token != token.strip() or not token.startsWith(CommandCasePrefix) or token.len > 16384:
      reject("token_invalid", "invalid or oversized command_case token")
    let node = parseJsonStrict(token[CommandCasePrefix.len .. ^1])
    if node.kind != JObject: reject("body_type", "command_case body must be an object")
    for k in node.keys:
      if k notin CommandCaseFields:
        result.reasonField = if k in UnknownCaseFieldLabels: k else: "other"
        reject("unknown_field", "unknown command_case field: " & k)
    for k in ["schema", "argv", "exit_code", "timeout_ms"]:
      if not node.hasKey(k): reject("missing_field", "missing command_case field: " & k)
    if node{"schema"}.getStr != CommandCaseSchema:
      reject("schema", "unsupported command_case schema")
    if node["argv"].kind != JArray or node["argv"].len notin 2..32:
      reject("argv_shape", "argv must contain 2..32 strings")
    var argv: seq[string]
    for item in node["argv"]:
      if item.kind != JString or not literalArg(item.getStr):
        reject("argv_literal", "unsafe or invalid literal argv")
      argv.add(item.getStr)
    if node["exit_code"].kind != JInt or node["exit_code"].getInt notin 0..125:
      reject("exit_code", "exit_code must be an integer 0..125")
    if node["timeout_ms"].kind != JInt or node["timeout_ms"].getInt notin 1..60000:
      reject("timeout_ms", "timeout_ms must be an integer 1..60000")
    for key in ["stdout_exact", "stderr_exact"]:
      if node.hasKey(key) and node[key].kind != JString:
        reject("exact_output_type", key & " must be a string (empty allowed)")
    if node.hasKey("stdout_json") and node.hasKey("stdout_exact"):
      reject("output_conflict", "stdout_json and stdout_exact are mutually exclusive")
    for key in ["stdout_contains", "stderr_contains"]:
      if node.hasKey(key):
        if node[key].kind != JArray or node[key].len == 0 or node[key].len > 16:
          reject("contains_type", key & " must be a non-empty bounded string array")
        for item in node[key]:
          if item.kind != JString or item.getStr.strip().len == 0:
            reject("contains_item", key & " requires non-empty strings")
    result.runtimeArgStart = 2
    if argv[0] in ["python", "python3"]:
      if argv[1] == "-m":
        result.runtimeArgStart = 3
        if argv.len < 3 or not safeModule(argv[2]):
          reject("python_module", "python -m requires a module name")
        if argv[2] == "unittest":
          result.runtimeArgStart = argv.len
          # Keep argv unchanged. Resolve only explicit local module selectors;
          # the executor must still attest every required file/directory.
          var targets: seq[string]
          var verbosity = ""
          for i in 3..<argv.len:
            if argv[i] in ["-v", "-q"]:
              if argv[i - 1] == "-s":
                reject("unittest_target", "unittest -s requires an immediate directory")
              if verbosity.len > 0:
                reject("unittest_target", "unittest accepts at most one verbosity flag")
              verbosity = argv[i]
            else:
              targets.add(argv[i])
          if targets.len == 3 and targets[0] == "discover" and
              argv[3] == "discover" and targets[1] == "-s" and
              safeRelativeCasePath(targets[2]) and not targets[2].startsWith("-"):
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
            reject("unittest_target", "unittest requires explicit local tests")
        else:
          let modulePath = argv[2].replace('.', '/')
          result.moduleAlternatives = @[modulePath & ".py", modulePath & "/__main__.py"]
      elif safeRelativeCasePath(argv[1]) and argv[1].endsWith(".py") and not argv[1].startsWith("-"):
        result.requiredFiles.add(argv[1])
      else:
        reject("python_entry", "python requires a relative .py entry or -m module; no inline code")
    elif argv[0] == "node":
      if not safeRelativeCasePath(argv[1]) or argv[1].startsWith("-") or
         not (argv[1].endsWith(".js") or argv[1].endsWith(".mjs") or argv[1].endsWith(".cjs")):
        reject("node_entry", "node requires a relative JavaScript entry; no inline code")
      result.requiredFiles.add(argv[1])
    elif argv[0] in ["nim", "go"]:
      let ext = if argv[0] == "nim": ".nim" else: ".go"
      if not safeRelativeCasePath(argv[1]) or argv[1].startsWith("-") or
         not argv[1].endsWith(ext):
        reject("compiled_entry", "compiled case requires a relative source entry; compiler flags are host-owned")
      result.compiler = argv[0]
      result.requiredFiles.add(argv[1])
      result.compileTimeoutMs = 60000
      if node.hasKey("compile_timeout_ms"):
        if node["compile_timeout_ms"].kind != JInt or node["compile_timeout_ms"].getInt notin 1..60000:
          reject("compile_timeout_ms", "compile_timeout_ms must be an integer 1..60000")
        result.compileTimeoutMs = node["compile_timeout_ms"].getInt.int64
    else:
      reject("executable", "unsupported command_case executable (python/python3/node/nim/go only)")
    if result.compiler.len == 0 and node.hasKey("compile_timeout_ms"):
      reject("compile_timeout_kind", "compile_timeout_ms is reserved for compiled cases")
    if node.hasKey("fixture_paths"):
      if node["fixture_paths"].kind != JArray or node["fixture_paths"].len > 16:
        reject("fixture_paths_type", "fixture_paths must be a bounded array")
      for item in node["fixture_paths"]:
        if item.kind != JString or not safeRelativeCasePath(item.getStr) or item.getStr notin argv:
          reject("fixture_path", "fixture path must be a relative literal argv item")
        if item.getStr notin result.requiredFiles: result.requiredFiles.add(item.getStr)
    if node.hasKey("stdin_text"):
      if node["stdin_text"].kind != JString or node["stdin_text"].getStr.len > MaxCaseInputBytes:
        reject("stdin_text", "stdin_text must be a string of at most 8192 bytes")
    let fixtures = node{"fixture_inputs"}
    if not fixtures.isNil:
      if fixtures.kind != JObject or fixtures.len == 0 or fixtures.len > 8:
        reject("fixture_inputs_type", "fixture_inputs must contain 1..8 named text files")
      var totalBytes = 0
      for name, value in fixtures.pairs:
        if name.len == 0 or name.len > 64 or name[0] == '.' or name in [".",".."]:
          reject("fixture_name", "invalid fixture name")
        for ch in name:
          if ch notin {'a'..'z','A'..'Z','0'..'9','_','-','.'}:
            reject("fixture_name", "fixture name must be a simple filename")
        if value.kind != JString:
          reject("fixture_value_type", "fixture_inputs values must be strings")
        totalBytes += value.getStr.len
        if totalBytes > MaxCaseInputBytes:
          reject("fixture_size", "fixture_inputs total exceeds 8192 bytes")
        if (CaseFixturePrefix & name) notin argv:
          reject("fixture_unused", "unused fixture input: " & name)
    for i, arg in argv:
      if arg.startsWith(CaseFixturePrefix):
        if i < result.runtimeArgStart or fixtures.isNil or
           not fixtures.hasKey(arg[CaseFixturePrefix.len .. ^1]):
          reject("fixture_placeholder", "fixture placeholder requires declared runtime input")
    result.payload = node
    result.spec = CheckSpec(schema: CheckSpecSchema, checkId: checkId(token),
      kind: ckCommand, cmd: argv, mandatory: true, timeoutMs: node["timeout_ms"].getInt.int64,
      expect: Expectation(hasExitCode: true, exitCode: node["exit_code"].getInt,
        customRule: token))
    # A bare successful exit is still a smoke check, not a behavioral proof.
    result.behavioral = node.hasKey("stdout_json") or
      node{"stdout_exact"}.getStr.len > 0 or node{"stderr_exact"}.getStr.len > 0 or
      node.hasKey("stdout_contains") or node.hasKey("stderr_contains") or
      (result.spec.expect.exitCode != 0 and
       (node.hasKey("stdout_exact") or node.hasKey("stderr_exact")))
    validateCheckSpec(result.spec)
    result.ok = true
  except CatchableError as e:
    result.reason = e.msg
    if result.reasonCode.len == 0: result.reasonCode = "case_json_or_validation"

proc commandCaseError*(token: string): string =
  if not isCommandCase(token): return ""
  let parsed = parseCommandCase(token)
  if not parsed.ok: return "invalid command_case: " & parsed.reason

proc commandCaseOutputFailures*(parsed: CommandCase; stdoutText, stderrText: string): seq[string] =
  if not parsed.ok: return @["invalid command_case: " & parsed.reason]
  let node = parsed.payload
  if node.hasKey("stdout_exact") and stdoutText != node["stdout_exact"].getStr:
    result.add("stdout_exact byte mismatch")
  if node.hasKey("stderr_exact") and stderrText != node["stderr_exact"].getStr:
    result.add("stderr_exact byte mismatch")
  for key in ["stdout_contains", "stderr_contains"]:
    let actual = if key == "stdout_contains": stdoutText else: stderrText
    for item in node{key}.getElems:
      if item.getStr notin actual: result.add(key & " missing expected substring")
  if node.hasKey("stdout_json"):
    try:
      # One JSON value on one line; optional final LF/CRLF, no extra lines.
      var line = stdoutText
      if line.endsWith("\n"):
        line.setLen(line.len - 1)
        if line.endsWith("\r"): line.setLen(line.len - 1)
      if '\r' in line or '\n' in line:
        raise newException(ValueError, "stdout is not one JSON line")
      if canonicalJson(parseJsonStrict(line)) != canonicalJson(node["stdout_json"]):
        result.add("stdout_json semantic mismatch")
    except CatchableError:
      result.add("stdout_json requires one strict JSON line (duplicate keys forbidden)")

proc compiledCaseCommands*(parsed: CommandCase; compilerPath, buildDir: string):
                           tuple[build, run: seq[string]] =
  ## Pure host recipe: no model-supplied compiler flags.
  if not parsed.ok or parsed.compiler notin ["nim", "go"]: return
  let binary = buildDir & "/program"
  let entry = parsed.spec.cmd[1]
  if parsed.compiler == "nim":
    result.build = @[compilerPath, "c", "--skipUserCfg:on", "--skipParentCfg:on",
      "--skipProjCfg:on", "--hints:off", "--warnings:off",
      "--nimcache:" & buildDir & "/nimcache", "--out:" & binary, entry]
  else:
    result.build = @[compilerPath, "build", "-trimpath", "-o", binary, "./" & entry]
  result.run = @[binary]
  if parsed.spec.cmd.len > 2:
    result.run.add(parsed.spec.cmd[2 .. ^1])

proc hasIndependentInputs*(parsed: CommandCase): bool =
  parsed.ok and (parsed.payload.hasKey("fixture_inputs") or parsed.payload.hasKey("stdin_text"))

proc caseInputManifest*(parsed: CommandCase; inputDir: string): JsonNode =
  ## Host-generated manifest, fully determined by the admitted token and private directory.
  result = %*{"fixture_files":newJArray(),"stdin":newJNull()}
  if not parsed.hasIndependentInputs: return
  let fixtures = parsed.payload{"fixture_inputs"}
  if not fixtures.isNil:
    for name,value in fixtures.pairs:
      let data = value.getStr
      result["fixture_files"].add(%*{"name":name,"path":inputDir & "/fixture-" & name,
        "sha256":sha256Hex(data),"bytes":data.len})
  if parsed.payload.hasKey("stdin_text"):
    let data = parsed.payload["stdin_text"].getStr
    result["stdin"] = %*{"path":inputDir & "/stdin","sha256":sha256Hex(data),"bytes":data.len}

proc materializedCaseArgv*(parsed: CommandCase; argv: seq[string]; inputDir: string): seq[string] =
  for arg in argv:
    if parsed.hasIndependentInputs and arg.startsWith(CaseFixturePrefix):
      result.add(inputDir & "/fixture-" & arg[CaseFixturePrefix.len .. ^1])
    else:
      result.add(arg)
