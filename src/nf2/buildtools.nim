import std/[os, strutils, json, tempfiles]
import ./[contracts,runner,store]

proc hexPreview(s: string): string =
  s[0..<min(250,s.len)].toHex()

proc compile*(plan: Plan; tree, output, data: string): Observation =
  let p = "/src/" & plan.entry
  require(fileExists(tree/plan.entry),"Point d'entrée manquant : " & plan.entry)
  let ext = plan.entry.splitFile.ext
  case plan.profile
  of "nim","desktop":
    require(ext == ".nim","Le profil Nim attend un fichier Nim")
    let nim = findExe("nim")
    if nim.len == 0: return Observation(cause:infrastructure,detail:"Nim indisponible")
    result = sandbox(tree,output,data,@[expandFilename(nim),"c","--hints:off","--warnings:off",
      "--skipUserCfg:on","--skipParentCfg:on","--skipProjCfg:on","--path:/src","--nimcache:/out/cache",
      "--mm:orc","-d:release","-o:/out/app",p],seconds=70)
  of "go":
    require(ext == ".go","Le profil Go attend un fichier Go")
    result = sandbox(tree,output,data,@["/usr/bin/go","build","-o","/out/app",p],seconds=90)
  of "python":
    require(ext == ".py","Le profil Python attend un fichier Python")
    result = sandbox(tree,output,data,@["/usr/bin/python3","-B","-E","-s","-c","import ast,sys; ast.parse(open(sys.argv[1], encoding='utf-8').read())",p])
  of "node":
    require(ext in [".js",".mjs",".cjs"],"Le profil Node attend une source JavaScript")
    result = sandbox(tree,output,data,@["/usr/bin/node","--check",p])
  else: raise newException(Invalid,"Profil inconnu")

proc appCommand*(plan: Plan; packaged = false): seq[string] =
  if packaged: return @["/src/bin/app"]
  let p = "/src/" & plan.entry
  case plan.profile
  of "nim","desktop","go": @["/out/app"]
  of "python": @["/usr/bin/python3","-B","-E","-s",p]
  else: @["/usr/bin/node",p]

# xwininfo can be the first and last client before GTK connects. Keep this
# private display alive across those probes until xvfb-run tears it down.
const Headless = @["/usr/bin/xvfb-run","-a","-s","-screen 0 1280x800x24 -extension GLX -nolisten tcp -noreset"]

const WindowWitness = """
"$@" &
app=$!
visible=0
while kill -0 "$app" 2>/dev/null; do
  for xid in $(xwininfo -root -tree 2>/dev/null | awk '$1 ~ /^0x[0-9a-f]+$/ && $0 ~ /[0-9][0-9][0-9]x[0-9][0-9]/ {print $1}'); do
    if xwininfo -id "$xid" 2>/dev/null | grep -q 'Map State: IsViewable'; then
      visible=1
      break
    fi
  done
  if [ "$visible" -eq 1 ]; then break; fi
  sleep 0.02
done
wait "$app" || exit $?
if [ "$visible" -eq 0 ]; then
  printf '%s\n' 'Aucune fenêtre utilisateur visible' >&2
  exit 16
fi
"""

proc normalizeNimOperator*(tree, diagnostic: string; mandate: seq[string]): string =
  ## Handle the compiler's combined prefix operator token on a sequence literal.
  for line in diagnostic.splitLines:
    if not line.startsWith("/src/") or "undeclared identifier: '%@'" notin line: continue
    let at = line.find('(')
    let comma = line.find(',',at+1)
    if at < 0 or comma <= at: continue
    let path = line[5..<at]
    if path notin mandate or not fileExists(tree/path): continue
    let row = parseInt(line[at+1..<comma])
    let original = readFile(tree/path)
    var lines = original.split('\n')
    if row < 1 or row > lines.len or lines[row-1].count("%@[") != 1: continue
    lines[row-1] = lines[row-1].replace("%@[","% @[")
    writeFile(tree/path,lines.join("\n"))
    return path

type CheckSet* = tuple[passed: bool, result: JsonNode, blocked: string]

proc graphicalResult(o: var Observation) =
  # xvfb-run is the observed process. Its own startup errors can collide
  # with non-zero app statuses. Only its successful path proves startup.
  if o.cause == regular and o.code != some(0):
    o.cause = indeterminate
    o.detail = "Statut non nul du lanceur graphique"
    o.code = none(int)

proc checks*(plan: Plan; probes: seq[Probe]; tree, output, scratch, source, phase: string;
    packaged = false): CheckSet =
  result = (true,newJArray(),"")
  let base = appCommand(plan,packaged)
  for probe in probes:
    let data = createTempDir("case-","",scratch)
    defer: removeDir(data)
    for index, step in probe.steps:
      # The planned smoke probe uses the same isolated display as the host probe.
      let graphicalSmoke = plan.profile == "desktop" and step.args == @["--nf-smoke"]
      let startup = if graphicalSmoke: Headless & base else: base
      var observed = sandbox(tree,output,data,startup & step.args,step.input,10)
      if graphicalSmoke: graphicalResult(observed)
      # A planned startup probe may delegate display startup to the host witness.
      # Warnings from GTK are recorded, separately from CLI stderr contracts.
      let smokeAlias = graphicalSmoke and source == "plan" and step.stderr.len == 0 and
        step.expected.strip == "NF_UI_READY" and step.exitCode == 0
      let ok = observed.accepts(step.exitCode) and observed.output == step.expected and
        (observed.errors == step.stderr or smokeAlias)
      result.result.add %*{"case":probe.name,"step":index+1,"origin":source,"phase":phase,"ok":ok,
        "observation":observed.evidence,"exit":observed.code,
        "stdoutSha256":digest(observed.output),"stderrSha256":digest(observed.errors),"expectedExit":step.exitCode,
        "stdoutHex":hexPreview(observed.output),"expectedHex":hexPreview(step.expected),
        "args":step.args,"stdinHex":hexPreview(step.input),
        "stderrHex":hexPreview(observed.errors),"observedText":excerpt(observed.output,250),
        "expectedText":excerpt(step.expected,250),"diagnostic":observed.describe & " " & excerpt(observed.errors,300)}
      if not ok:
        result.passed = false
        if observed.uncertain:
          result.blocked = observed.describe
          return
        break
  if plan.profile == "desktop" and source == "plan":
    let data = createTempDir("ui-","",scratch)
    defer: removeDir(data)
    var obs = sandbox(tree,output,data,
      Headless & @["/bin/sh","-c",WindowWitness,"nf-window"] & base & @["--nf-smoke"],seconds=12)
    graphicalResult(obs)
    if obs.uncertain: result.blocked = obs.describe
    let ok = obs.accepts(0) and obs.output.strip == "NF_UI_READY"
    result.passed = result.passed and ok
    result.result.add %*{"case":"native-window","phase":phase,"origin":"host","ok":ok,
      "observation":obs.evidence,"exit":obs.code,"expectedExit":0,"stdout":excerpt(obs.output,2400),"stderr":excerpt(obs.errors,2400)}

proc pack*(plan: Plan; tree, built, release, archive, scratch: string; make: var Observation): JsonNode =
  createDir(release)
  putFiles(release/"source",snapshot(tree))
  createDir(release/"bin")
  if plan.profile in ["nim","desktop","go"]:
    require(fileExists(built/"app") and getFileSize(built/"app") <= 16_777_216,"Exécutable manquant ou trop grand")
    copyFileWithPermissions(built/"app",release/"bin/app")
  else:
    let program = if plan.profile == "python": "python3 -B -E -s" else: "node"
    writeFile(release/"bin/app","#!/bin/sh\nbase=$(CDPATH= cd -- \"$(dirname -- \"$0\")/..\" && pwd)\nexec " &
      program & " \"$base/source/" & plan.entry & "\" \"$@\"\n")
    setFilePermissions(release/"bin/app",{fpUserRead,fpUserWrite,fpUserExec,fpGroupRead,fpGroupExec,fpOthersRead,fpOthersExec})
  if not fileExists(release/"README.md"):
    writeFile(release/"README.md","# " & plan.title & "\n\n" & plan.intent &
      "\n\nLinux amd64. Lancer bin/app depuis le paquet. Profil " & plan.profile &
      ". Le profil desktop requiert GTK4. Python et Node requièrent leur interpréteur local.\n")
  result = manifest(release)
  writeFile(release/"contents.json",$result)
  make = invoke(@["/usr/bin/tar","--sort=name","--mtime=@0","--owner=0","--group=0","--numeric-owner",
    "-czf",archive,"-C",release,"."],scratch,"",CleanEnv,30)

proc extract*(archive, dest: string): Observation =
  createDir(dest)
  invoke(@["/usr/bin/tar","-xzf",archive,"--no-same-owner","-C",dest],dest,"",CleanEnv)
