## One editing context per (workspace, project, selected mission). A mission
## identifies a version even when two projects have homonymous source files.
import std/[json, jsonutils, os, strutils, sysrand]
import ./[contracts, store]

type
  Owner* = object
    root*, project*, run*: string
  Editor* = object
    prompt*, workflow*, filePath*, currentFile*, code*: string
    importPath*, exportPath*, budget*, edgeSource*, edgeTarget*: string
    planLoaded*: bool
    edits*: seq[FileData]  # saved overlays only, never the unsaved buffer
  Draft* = object
    owner*: Owner
    id*: string
    revision*: int
    body*: Editor

const
  Provenance* = "Provenance incompatible. Resélectionnez le projet et sa version."
  Legacy* = "Chemin interne refusé. Inspectez le brouillon puis copiez explicitement les fichiers vérifiés dans un dossier externe."

proc owner*(s: Store; project, run: string): Owner =
  require(identifier(project), "Identifiant du projet requis")
  if run.len != 0:
    require(s.rows("SELECT 1 FROM runs WHERE project=? AND id=?", project, run).len == 1, Provenance)
  Owner(root:s.root, project:project, run:run)

proc checkSelection*(selected: Owner; root, project, run: string) =
  require(selected.project.len > 0 and selected == Owner(root:root, project:project, run:run),
    "Sélection incohérente. Choisissez la mission ou utilisez Nouveau pour un autre projet.")

proc draftPath*(d: Draft): string = "draft:" & d.id

proc studioRuns*(s: Store): seq[seq[string]] =
  # Keep older versions with recoverable edits accessible after restart.
  s.rows("""SELECT id,project FROM runs WHERE rowid IN
    (SELECT rowid FROM runs ORDER BY rowid DESC LIMIT 200)
    OR id IN (SELECT run FROM studio_drafts_v1 WHERE run!='')
    ORDER BY rowid DESC""")

proc loadDraft*(s: Store; who: Owner): Draft =
  require(s.owner(who.project, who.run) == who, Provenance)
  let found = s.rows("SELECT id,revision,body FROM studio_drafts_v1 WHERE project=? AND run=?",
                     who.project, who.run)
  result.owner = who
  if found.len == 0:
    for b in urandom(16): result.id.add toHex(b).toLowerAscii()
    result.body.budget = "1800000"
  else:
    result.id = found[0][0]
    result.revision = parseInt(found[0][1])
    result.body = parseJson(found[0][2]).jsonTo(Editor)

proc persist*(s: Store; d: var Draft; body: Editor) =
  require(s.owner(d.owner.project, d.owner.run) == d.owner, Provenance)
  if d.revision > 0 and d.body == body: return
  let payload = $toJson(body)
  s.transaction:
    if d.revision == 0:
      discard s.rows("INSERT OR IGNORE INTO studio_drafts_v1 VALUES(?,?,?,1,?)",
                     d.id, d.owner.project, d.owner.run, payload)
    else:
      discard s.rows("""UPDATE studio_drafts_v1 SET body=?,revision=revision+1
        WHERE id=? AND project=? AND run=? AND revision=?""",
        payload, d.id, d.owner.project, d.owner.run, $d.revision)
    require(s.rows("SELECT changes()")[0][0] == "1",
      "Brouillon modifié dans une autre fenêtre. Conservez vos modifications avant de quitter.")
  inc d.revision
  d.body = body

proc checkBase*(s: Store; who: Owner; parent: string) =
  var base = ""
  if who.run.len > 0:
    let state = s.rows("SELECT state,parent_release FROM runs WHERE id=?", who.run)[0]
    base = if state[0] == "done": who.run else: state[1]
  require(base == parent and s.latest(who.project) == base, "Provenance périmée. Sélectionnez la dernière version.")

proc submitted*(s: Store; req: Request; parent: string): Editor =
  ## Resolve metadata first. No selection by draft id alone, including for
  ## runs which happen to have identical ids in a different workspace.
  let who = s.owner(req.project, req.targetRun)
  s.checkBase(who, parent)
  let row = s.rows("""SELECT body FROM studio_drafts_v1
    WHERE project=? AND run=? AND id=? AND revision=?""",
    who.project, who.run, req.draftId, req.revision)
  require(row.len == 1, Provenance)
  result = parseJson(row[0][0]).jsonTo(Editor)
  require(parseBiggestInt(result.budget) == req.limit, Provenance)
  if result.importPath.strip.startsWith("draft:"):
    require(result.importPath.strip == "draft:" & req.draftId, Provenance)

proc externalPath*(path: string) =
  ## Reject both the spelling and its real target, including an alias below
  ## a second workspace. A not-yet-created export uses its nearest ancestor.
  if path.len == 0: return
  require(not path.startsWith("draft:"), Legacy)
  var existing = path
  while not (fileExists(existing) or dirExists(existing)):
    require(not symlinkExists(existing), Legacy)
    let parent = existing.parentDir
    if parent.len == 0 or parent == existing: break
    existing = parent
  let absolute = path.absolutePath.normalizedPath
  var real = absolute
  if fileExists(existing) or dirExists(existing):
    real = expandFilename(existing)
    if existing != path: real = (real / relativePath(absolute, existing.absolutePath)).normalizedPath
  for candidate in [absolute, real]:
    for ancestor in candidate.parentDirs(inclusive=true):
      if fileExists(ancestor / "control.sqlite"):
        let head = candidate.relativePath(ancestor).split('/')[0]
        require(candidate != ancestor and head notin ["drafts", "workflows", "runs"] and
                not head.startsWith("control.sqlite"), Legacy)

type Pending* = object
  origin*: Owner
  epoch*: int
  command*: string

proc follow*(job: Pending; active: Owner; epoch: int): bool =
  job.command.len > 0 and job.origin == active and job.epoch == epoch
