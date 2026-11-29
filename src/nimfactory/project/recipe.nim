## Declarative nimfactory.recipe/0.2 loader, validator, detector, and CheckSpec bridge.
## Re-exports contracts/planning.ProjectRecipe with zero contract-layer changes.

import std/[os, json, strutils, tables, options, algorithm]
import ../contracts/[ids, errors, checks, planning]

export planning.RecipeSchema, planning.RecipeDetect, planning.ProjectRecipe
export planning.validateProjectRecipe, planning.projectRecipeToJson
export planning.projectRecipeFromJson, planning.projectRecipeFromJsonStrict

type
  LoadedRecipe* = object
    found*: bool
    path*: string
    recipe*: ProjectRecipe
    rawJson*: string
    error*: string

proc isUnsafeRelativePath*(path: string): bool =
  if '\0' in path:
    return true
  let norm = path.replace('\\', '/')
  if norm in ["", "."] or norm.startsWith("/") or norm.endsWith("/") or
     norm.endsWith("/.") or (norm.len >= 2 and norm[1] == ':'):
    return true
  for seg in norm.split('/'):
    if seg in ["", ".", ".."]:
      return true
  false

proc recipePath*(cwd: string): string =
  let trimmed = cwd.strip()
  if trimmed.len == 0:
    return ""
  absolutePath(trimmed) / "recipe.json"

proc loadRecipeFromFile*(path: string): ProjectRecipe =
  ## Strict file loader; raises FactoryError on missing or invalid recipe file.
  if path.strip().len == 0 or not fileExists(path):
    raise newFactoryError(fecMissingRequiredInput,
      "recipe file not found: " & path, phase = "planning")
  let raw = readFile(path)
  projectRecipeFromJsonStrict(raw)

proc tryLoadProjectRecipe*(cwd: string): LoadedRecipe =
  ## Missing recipe.json -> found=false, error="".
  ## Present but invalid JSON/schema/CheckSpec -> found=false, error=<msg>.
  let p = recipePath(cwd)
  result.path = p
  result.found = false
  result.error = ""
  if p.len == 0 or not fileExists(p):
    return
  try:
    result.rawJson = readFile(p)
    result.recipe = projectRecipeFromJsonStrict(result.rawJson)
    result.found = true
  except CatchableError as e:
    result.found = false
    result.error = e.msg

proc loadProjectRecipe*(cwd: string): LoadedRecipe =
  ## Missing recipe.json -> found=false; invalid recipe.json -> raises FactoryError.
  result = tryLoadProjectRecipe(cwd)
  if result.error.len > 0:
    raise newFactoryError(fecValidationFailed,
      "invalid recipe.json (" & result.path & "): " & result.error,
      phase = "planning")

proc detectRecipe*(cwd: string; recipesDir = ""): LoadedRecipe =
  ## Loads cwd/recipe.json if present (failing closed on invalid recipe.json);
  ## otherwise matches detect.files against *.json in recipesDir.
  let direct = tryLoadProjectRecipe(cwd)
  if direct.found or direct.error.len > 0:
    return direct
  if cwd.strip().len == 0 or not dirExists(cwd) or
     recipesDir.strip().len == 0 or not dirExists(recipesDir):
    return LoadedRecipe(found: false, path: "", error: "")

  var candidates: seq[string] = @[]
  for kind, path in walkDir(recipesDir):
    if kind in {pcFile, pcLinkToFile} and path.endsWith(".json"):
      candidates.add(path)
  candidates.sort()

  var bestScore = -1
  var bestLoaded = LoadedRecipe(found: false, path: "", error: "")
  for candPath in candidates:
    var r: ProjectRecipe
    var raw = ""
    try:
      raw = readFile(candPath)
      r = projectRecipeFromJsonStrict(raw)
    except CatchableError:
      continue
    if r.detect.files.len == 0:
      continue
    var allPresent = true
    for rel in r.detect.files:
      if isUnsafeRelativePath(rel) or not fileExists(cwd / rel):
        allPresent = false
        break
    if allPresent and r.detect.files.len > bestScore:
      bestScore = r.detect.files.len
      bestLoaded = LoadedRecipe(
        found: true,
        path: absolutePath(candPath),
        recipe: r,
        rawJson: raw,
        error: ""
      )
  bestLoaded

proc recipeCheckIds*(r: ProjectRecipe): seq[string] =
  result = @[]
  for chk in r.checks:
    let cid = $chk.checkId
    if cid.len > 0 and cid notin result:
      result.add(cid)

proc recipeMandatoryCheckIds*(r: ProjectRecipe): seq[string] =
  result = @[]
  for chk in r.checks:
    if chk.mandatory:
      let cid = $chk.checkId
      if cid.len > 0 and cid notin result:
        result.add(cid)

proc recipeBuildCheck*(r: ProjectRecipe; id = "build"): Option[CheckSpec] =
  if r.build.len == 0 or r.build[0].strip().len == 0:
    return none(CheckSpec)
  some(CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId(if id.strip().len > 0: id.strip() else: "build"),
    kind: ckCommand,
    cmd: r.build,
    expect: Expectation(hasExitCode: true, exitCode: 0),
    mandatory: true,
    timeoutMs: 60_000'i64
  ))

proc recipeRunCheck*(r: ProjectRecipe; extraArgs: openArray[string] = @[];
                     expect = Expectation(hasExitCode: true, exitCode: 0);
                     id = "program_runs"): Option[CheckSpec] =
  if r.run.len == 0 or r.run[0].strip().len == 0:
    return none(CheckSpec)
  var effExpect = expect
  if not effExpect.hasAssertions():
    effExpect.hasExitCode = true
    effExpect.exitCode = 0
  var fullCmd = r.run
  for arg in extraArgs:
    fullCmd.add(arg)
  some(CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId(if id.strip().len > 0: id.strip() else: "program_runs"),
    kind: ckCommand,
    cmd: fullCmd,
    expect: effExpect,
    mandatory: true,
    timeoutMs: 30_000'i64
  ))

proc recipeCheckSpecs*(r: ProjectRecipe; filterIds: openArray[string] = @[];
                       includeImplicitBuildRun = false): seq[CheckSpec] =
  result = @[]
  var seen = initTable[string, bool]()
  for chk in r.checks:
    let cid = $chk.checkId
    if filterIds.len == 0 or cid in filterIds:
      result.add(chk)
      seen[cid] = true
  if includeImplicitBuildRun:
    let wantBuild = filterIds.len == 0 or "build" in filterIds or "compile" in filterIds
    if wantBuild and "build" notin seen and "compile" notin seen:
      let buildId = if "compile" in filterIds: "compile" else: "build"
      let bc = recipeBuildCheck(r, id = buildId)
      if bc.isSome:
        result.add(bc.get())
        seen[buildId] = true
    let wantRun = filterIds.len == 0 or "program_runs" in filterIds
    if wantRun and "program_runs" notin seen:
      let rc = recipeRunCheck(r)
      if rc.isSome:
        result.add(rc.get())
        seen["program_runs"] = true

proc recipeEnvPairs*(r: ProjectRecipe): seq[(string, string)] =
  result = @[]
  var keys: seq[string] = @[]
  for k in r.env.keys:
    keys.add(k)
  keys.sort()
  for k in keys:
    result.add((k, r.env[k]))

proc stripTrailingSep(p: string): string =
  result = p
  while result.len > 1 and result[^1] in {'/', '\\'}:
    result.setLen(result.len - 1)

proc resolveSymlinkChain(path: string; depth = 0): string =
  if depth > 16:
    return path
  if symlinkExists(path):
    let target = expandSymlink(path)
    let nextPath =
      if isAbsolute(target): target
      else: parentDir(path) / target
    return resolveSymlinkChain(nextPath, depth + 1)
  path

proc canonicalScaffoldPath(p: string): string =
  if p.len == 0:
    return ""
  let absP = if isAbsolute(p): p else: absolutePath(p)
  try:
    if fileExists(absP) or dirExists(absP):
      return stripTrailingSep(expandFilename(absP))
  except OSError:
    discard
  var cur = "/"
  for seg in absP.replace('\\', '/').split('/'):
    if seg.len == 0 or seg == ".":
      continue
    if seg == "..":
      cur = resolveSymlinkChain(cur)
      let par = parentDir(cur)
      cur = if par.len == 0: "/" else: stripTrailingSep(par)
    else:
      cur = if cur == "/": "/" & seg else: cur & "/" & seg
      cur = resolveSymlinkChain(cur)
  stripTrailingSep(cur)

proc applyRecipeScaffold*(r: ProjectRecipe; workDir: string): seq[string] =
  ## Materialize non-null JObject/JArray/JString scaffold entries under workDir
  ## with strict relative-path, symlink, and canonical containment checks.
  result = @[]
  if r.scaffold.isNil or r.scaffold.kind == JNull:
    return
  if workDir.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "applyRecipeScaffold requires non-empty workDir", phase = "planning")
  let baseDir = stripTrailingSep(absolutePath(workDir))
  createDir(baseDir)
  let canonBase = canonicalScaffoldPath(baseDir)
  let basePrefix = if canonBase == "/": "/" else: canonBase & $DirSep

  proc materializeFile(relPath, content: string; created: var seq[string]) =
    let normRel = relPath.strip().replace('\\', '/')
    if isUnsafeRelativePath(normRel):
      raise newFactoryError(fecValidationFailed,
        "unsafe relative scaffold path: " & relPath, phase = "planning")
    var cur = baseDir
    for seg in normRel.split('/'):
      cur = cur / seg
      if symlinkExists(cur):
        raise newFactoryError(fecSafetyGateDenied,
          "symlink component forbidden in scaffold path: " & relPath,
          phase = "planning")
    let dest = baseDir / normRel
    let par = stripTrailingSep(parentDir(dest))
    let canonPar = if par.len > 0: canonicalScaffoldPath(par) else: canonBase
    let canonDest = canonicalScaffoldPath(dest)
    let parContained = canonPar == canonBase or canonPar.startsWith(basePrefix)
    let destContained = canonDest.startsWith(basePrefix)
    if not (parContained and destContained):
      raise newFactoryError(fecSafetyGateDenied,
        "scaffold path escapes workDir: " & relPath, phase = "planning")
    if par.len > 0:
      createDir(par)
    writeFile(dest, content)
    created.add(normRel)

  case r.scaffold.kind
  of JObject:
    var keys: seq[string] = @[]
    for k in r.scaffold.keys:
      keys.add(k)
    keys.sort()
    for relPath in keys:
      let val = r.scaffold[relPath]
      if val.kind != JString:
        raise newFactoryError(fecValidationFailed,
          "scaffold entry '" & relPath & "' must be a string", phase = "planning")
      materializeFile(relPath, val.getStr(), result)
  of JArray:
    for idx, item in r.scaffold.getElems():
      case item.kind
      of JString:
        let relPath = item.getStr()
        if relPath.strip().len > 0:
          materializeFile(relPath, "", result)
      of JObject:
        if not item.hasKey("path") or item["path"].kind != JString:
          raise newFactoryError(fecValidationFailed,
            "scaffold array object at index " & $idx & " requires string 'path'",
            phase = "planning")
        let relPath = item["path"].getStr()
        let content =
          if item.hasKey("content"):
            if item["content"].kind != JString:
              raise newFactoryError(fecValidationFailed,
                "scaffold entry '" & relPath & "' content must be string",
                phase = "planning")
            item["content"].getStr()
          else:
            ""
        materializeFile(relPath, content, result)
      else:
        raise newFactoryError(fecValidationFailed,
          "unsupported scaffold array element at index " & $idx, phase = "planning")
  of JString:
    let raw = r.scaffold.getStr().strip()
    if raw.len > 0:
      materializeFile(raw, "", result)
  else:
    raise newFactoryError(fecValidationFailed,
      "recipe.scaffold must be null, string, array, or object", phase = "planning")

proc recipeToSummaryPrompt*(r: ProjectRecipe; maxBytes = 4_000): string =
  var lines: seq[string] = @[]
  lines.add("recipe_id: " & $r.recipeId)
  lines.add("language: " & r.detect.language)
  lines.add("detect.files: " &
    (if r.detect.files.len > 0: r.detect.files.join(", ") else: "(none)"))
  lines.add("build: " &
    (if r.build.len > 0: r.build.join(" ") else: "(none)"))
  lines.add("run: " &
    (if r.run.len > 0: r.run.join(" ") else: "(none)"))
  if r.checks.len > 0:
    lines.add("checks:")
    for chk in r.checks:
      var detail = ""
      case chk.kind
      of ckCommand:
        detail = "cmd=" & chk.cmd.join(" ")
      of ckOracle:
        detail = "oracle_ref=" & $chk.oracleRef
      of ckStructural:
        if chk.structuralRule.len > 0:
          detail = "rule=" & chk.structuralRule
        elif chk.expect.customRule.len > 0:
          detail = "rule=" & chk.expect.customRule
        elif chk.expect.expectedArtifacts.len > 0:
          detail = "artifacts=" & chk.expect.expectedArtifacts.join(",")
      lines.add("  - " & $chk.checkId & " [" & $chk.kind &
        (if chk.mandatory: ", mandatory" else: ", optional") & "] " & detail)
  else:
    lines.add("checks: (none)")
  var envKeys: seq[string] = @[]
  for k in r.env.keys:
    envKeys.add(k)
  envKeys.sort()
  lines.add("env_keys: " & (if envKeys.len > 0: envKeys.join(", ") else: "(none)"))
  let body = lines.join("\n")
  if maxBytes > 0 and body.len > maxBytes:
    body[0 ..< maxBytes] & "\n..."
  else:
    body
