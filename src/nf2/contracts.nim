import std/[json, strutils, sets, algorithm, os]

type
  Invalid* = object of CatchableError
  FileData* = object
    path*, content*: string
  Step* = object
    args*: seq[string]
    input*, expected*, stderr*: string
    exitCode*: int
  Probe* = object
    name*: string
    steps*: seq[Step]
  Work* = object
    name*: string
    paths*, dependencies*: seq[string]
    objective*: string
  Plan* = object
    title*, intent*, question*, profile*, entry*: string
    obligations*: seq[string]
    work*: seq[Work]
    probes*: seq[Probe]
  Request* = object
    prompt*, profile*, command*, project*, base*, oracle*, script*, workflow*: string
    targetRun*, draftId*, revision*, promptFile*: string
    useDraftPlan*: bool
    limit*: int64
  Observation* = object
    code*: int
    output*, errors*: string

const Profiles* = ["nim", "desktop", "python", "node", "go"]
const MaxSource* = 384 * 1024
const ModelName* = "gpt-5.4-mini-2026-03-17"

proc require*(ok: bool; msg: string) =
  if not ok: raise newException(Invalid, msg)

proc identifier*(s: string): bool =
  s.len in 1..64 and s.allCharsInSet(Letters + Digits + {'-', '_'})

proc pathValid*(s: string): bool =
  if s.len notin 1..180 or s[0] == '/' or
      not s.allCharsInSet(Letters + Digits + {'-', '_', '/', '.'}): return false
  for part in s.split('/'):
    if part.len == 0 or part[0] == '.' or part[0] == '-': return false
  true

proc fields*(j: JsonNode; names: openArray[string]) =
  require(j.kind == JObject, "Objet JSON attendu")
  require(j.len == names.len, "Champs attendus : " & names.join(", "))
  for key in names: require(j.hasKey(key), "Champ manquant : " & key)

proc stringField*(j: JsonNode; key: string; maxLen = 2048): string =
  require(j.hasKey(key) and j[key].kind == JString, "Chaîne attendue : " & key)
  result = j[key].getStr()
  require(result.len <= maxLen and '\0' notin result, "Champ hors limites : " & key)

proc listStrings(j: JsonNode; key: string; count, size: int): seq[string] =
  require(j.hasKey(key) and j[key].kind == JArray and j[key].len <= count, "Liste invalide : " & key)
  for v in j[key]:
    require(v.kind == JString and v.getStr.len <= size and '\0' notin v.getStr, "Valeur de liste invalide")
    result.add v.getStr

proc hexBytes(s: string): string =
  require(s.len mod 2 == 0 and s.allCharsInSet(HexDigits), "Octets hexadécimaux invalides")
  result = newString(s.len div 2)
  for i in 0..<result.len: result[i] = char(parseHexInt(s[i*2..i*2+1]))

proc decodeProbes*(a: JsonNode): seq[Probe] =
  require(a.kind == JArray and a.len in 1..16, "De 1 à 16 contrôles attendus")
  var names = initHashSet[string]()
  for j in a:
    j.fields(["name", "steps"])
    let name = j.stringField("name", 64)
    require(identifier(name) and name notin names, "Nom de contrôle invalide : " & name)
    names.incl name
    require(j["steps"].kind == JArray and j["steps"].len in 1..8, "Nombre d'étapes invalide")
    var probe = Probe(name: name)
    for s in j["steps"]:
      let textFormat = s.hasKey("stdoutText")
      if textFormat:
        s.fields(["args", "stdinText", "stdinHex", "stdoutText", "stderrText", "exit"])
      else:
        s.fields(["args", "stdinHex", "stdoutHex", "stderrHex", "exit"])
      require(s["exit"].kind == JInt and s["exit"].getInt in 0..125, "Code de sortie invalide")
      let encoded = s.stringField("stdinHex", 8192)
      let input = if textFormat and encoded.len == 0: s.stringField("stdinText",4096) else: hexBytes(encoded)
      if textFormat and encoded.len > 0:
        require(s.stringField("stdinText",4096) == "", "Une seule représentation de stdin est admise")
      probe.steps.add Step(args: s.listStrings("args", 16, 512), input:input,
        expected: (if textFormat: s.stringField("stdoutText",4096) else: hexBytes(s.stringField("stdoutHex",8192))),
        stderr: (if textFormat: s.stringField("stderrText",4096) else: hexBytes(s.stringField("stderrHex",8192))),
        exitCode: s["exit"].getInt)
    result.add probe

proc agreeWithOracle*(proposed, oracle: seq[Probe]) =
  # Each probe starts with a fresh data directory. Identical histories should
  # yield the same outputs and statuses even if probe names differ.
  for modelCase in proposed:
    for independentCase in oracle:
      for i in 0..<min(modelCase.steps.len,independentCase.steps.len):
        let a = modelCase.steps[i]
        let b = independentCase.steps[i]
        if a.args != b.args or a.input != b.input: break
        require(a.expected == b.expected and a.stderr == b.stderr and a.exitCode == b.exitCode,
          "Contrôle " & modelCase.name & " contradictoire avec l'oracle " & independentCase.name)

proc normalizeWithOracle*(proposed: var Plan; document: JsonNode; oracle: seq[Probe]): JsonNode =
  ## Resolve only observations of the same invocation in the same fixture history.
  ## Keep every test and all independent oracle bytes.
  result = newJArray()
  for p, modelCase in proposed.probes.mpairs:
    for independentCase in oracle:
      for i in 0..<min(modelCase.steps.len,independentCase.steps.len):
        let before = modelCase.steps[i]
        let authoritative = independentCase.steps[i]
        if before.args != authoritative.args or before.input != authoritative.input: break
        if before.expected == authoritative.expected and before.stderr == authoritative.stderr and
            before.exitCode == authoritative.exitCode: continue
        result.add %*{"case":modelCase.name,"step":i+1,"oracle":independentCase.name,
          "previousExit":before.exitCode,"previousOutputHex":before.expected.toHex()}
        modelCase.steps[i] = authoritative
        document["probes"][p]["steps"].elems[i] = %*{"args":authoritative.args,
          "stdinHex":authoritative.input.toHex(),"stdoutHex":authoritative.expected.toHex(),
          "stderrHex":authoritative.stderr.toHex(),"exit":authoritative.exitCode}

proc verifyTopology*(work: seq[Work]): seq[Work] =
  var unique = initHashSet[string]()
  var paths = initHashSet[string]()
  for task in work:
    require(identifier(task.name) and task.name notin unique and task.paths.len > 0,
      "Travail invalide : " & task.name)
    unique.incl task.name
    for path in task.paths:
      require(pathValid(path) and path notin paths, "Écriture en conflit : " & path)
      require(path.split('/')[0] notin ["bin", "release", "state"], "Chemin réservé : " & path)
      paths.incl path
  for p in paths:
    var parent = p.parentDir()
    while parent.len > 0:
      require(parent notin paths, "Fichier utilisé comme répertoire : " & parent)
      parent = parent.parentDir()
  var completed = initHashSet[string]()
  while result.len < work.len:
    let before = result.len
    for task in work:
      if task.name in completed: continue
      var ready = true
      for dep in task.dependencies:
        require(dep in unique, "Dépendance inconnue : " & dep)
        if dep notin completed: ready = false
      if ready:
        completed.incl task.name
        result.add task
    require(result.len > before, "Cycle dans le workflow")

proc decodePlan*(j: JsonNode; requested: string): Plan =
  j.fields(["title", "intent", "question", "profile", "entry", "obligations", "work", "probes"])
  result.title = j.stringField("title", 120)
  result.intent = j.stringField("intent", 4096)
  result.question = j.stringField("question", 1000)
  result.profile = j.stringField("profile", 32)
  result.entry = j.stringField("entry", 180)
  result.obligations = j.listStrings("obligations", 16, 512)
  require(j["work"].kind == JArray and j["work"].len <= 10, "Graphe trop grand")
  if result.question.len > 0: return
  require(result.profile in Profiles and (requested == "auto" or requested == result.profile), "Profil incompatible")
  require(pathValid(result.entry) and result.title.len > 0 and result.intent.len > 0 and result.obligations.len > 0,
    "Intention, point d'entrée et obligations requis")
  for item in j["work"]:
    item.fields(["name", "paths", "dependencies", "objective"])
    result.work.add Work(name: item.stringField("name", 64), paths: item.listStrings("paths", 16, 180),
      dependencies: item.listStrings("dependencies", 10, 64), objective: item.stringField("objective"))
  require(result.work.len > 0, "Au moins un travail requis")
  result.work = verifyTopology(result.work)
  result.probes = decodeProbes(j["probes"])
  var positive = false
  for probe in result.probes:
    for s in probe.steps:
      if s.exitCode == 0: positive = true
  require(positive, "Un contrôle positif est indispensable")

proc decodeFiles*(j: JsonNode; allowed: seq[string]): seq[FileData] =
  j.fields(["files"])
  require(j["files"].kind == JArray and j["files"].len in 1..24, "Fichiers attendus")
  var seen = initHashSet[string]()
  var total = 0
  for v in j["files"]:
    v.fields(["path", "content"])
    let p = v.stringField("path", 180)
    let c = v.stringField("content", MaxSource)
    require(pathValid(p) and p in allowed and p notin seen, "Écriture hors mandat : " & p)
    seen.incl p
    total += c.len
    require(total <= MaxSource, "Candidat trop grand")
    result.add FileData(path: p, content: c)

proc orderedPaths*(files: seq[FileData]): seq[string] =
  for f in files: result.add f.path
  result.sort()
