import std/[json, os, strutils, times, posix]
import ./contracts

const Lib = "libsqlite3.so.0"
type
  Db = pointer
  Stmt = pointer
  Store* = object
    db: Db
    root*: string

proc sqlite3_open_v2(fn: cstring; db: ptr Db; flags: cint; vfs: cstring): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_busy_timeout(db: Db; ms: cint): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_close(db: Db): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_errmsg(db: Db): cstring {.cdecl, importc, dynlib: Lib.}
proc sqlite3_prepare_v2(db: Db; sql: cstring; n: cint; s: ptr Stmt; tail: pointer): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_bind_text(s: Stmt; i: cint; value: cstring; n: cint; release: pointer): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_column_count(s: Stmt): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_column_text(s: Stmt; i: cint): cstring {.cdecl, importc, dynlib: Lib.}
proc sqlite3_step(s: Stmt): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_finalize(s: Stmt): cint {.cdecl, importc, dynlib: Lib.}
proc sqlite3_changes(db: Db): cint {.cdecl, importc, dynlib: Lib.}
proc shaRaw(p: pointer; n: csize_t; md: pointer): pointer {.cdecl, importc: "SHA256", dynlib: "libcrypto.so.3".}

proc digest*(s: string): string =
  var raw: array[32, uint8]
  discard shaRaw(if s.len > 0: unsafeAddr s[0] else: nil, csize_t s.len, addr raw[0])
  for b in raw: result.add toHex(b).toLowerAscii()

proc rows*(s: Store; sql: string; args: varargs[string]): seq[seq[string]] =
  var st: Stmt
  require(sqlite3_prepare_v2(s.db, sql.cstring, -1, addr st, nil) == 0, $sqlite3_errmsg(s.db))
  defer: discard sqlite3_finalize(st)
  for i, value in args:
    require(sqlite3_bind_text(st, cint(i + 1), value.cstring, cint value.len,
      cast[pointer](-1)) == 0, $sqlite3_errmsg(s.db))
  while true:
    case sqlite3_step(st)
    of 100:
      var row: seq[string]
      for col in 0..<sqlite3_column_count(st):
        row.add $sqlite3_column_text(st, col)
      result.add row
    of 101: break
    else: raise newException(Invalid, $sqlite3_errmsg(s.db))

proc close*(s: Store) = discard sqlite3_close(s.db)
proc openStore*(root: string): Store =
  result.root = root.absolutePath()
  if not dirExists(result.root):
    createDir(result.root)
    setFilePermissions(result.root, {fpUserRead, fpUserWrite, fpUserExec})
  require(not symlinkExists(result.root),"L'espace de travail doit être un répertoire réel")
  require(sqlite3_open_v2((result.root / "control.sqlite").cstring, addr result.db, 6, nil) == 0, "Ouverture SQLite impossible")
  discard sqlite3_busy_timeout(result.db, 5000)
  discard result.rows("PRAGMA journal_mode=WAL")
  discard result.rows("PRAGMA synchronous=FULL")
  discard result.rows("PRAGMA foreign_keys=ON")
  discard result.rows("CREATE TABLE IF NOT EXISTS limits (id INTEGER PRIMARY KEY CHECK(id=1), ceiling INTEGER NOT NULL)")
  discard result.rows("""CREATE TABLE IF NOT EXISTS runs (
    id TEXT PRIMARY KEY, project TEXT NOT NULL, command TEXT NOT NULL, fingerprint TEXT NOT NULL,
    request TEXT NOT NULL, state TEXT NOT NULL, stop TEXT NOT NULL DEFAULT '',
    epoch INTEGER NOT NULL DEFAULT 0, ceiling INTEGER NOT NULL,
    plan TEXT NOT NULL DEFAULT '', receipt TEXT NOT NULL DEFAULT '',
    parent_release TEXT NOT NULL DEFAULT '', UNIQUE(project,command))""")
  discard result.rows("""CREATE TABLE IF NOT EXISTS studio_drafts_v1 (
    id TEXT PRIMARY KEY, project TEXT NOT NULL, run TEXT NOT NULL,
    revision INTEGER NOT NULL, body TEXT NOT NULL, UNIQUE(project,run))""")
  discard result.rows("""CREATE TABLE IF NOT EXISTS effects (
    run TEXT NOT NULL REFERENCES runs(id), id TEXT NOT NULL,
    epoch INTEGER NOT NULL, fingerprint TEXT NOT NULL, reserve INTEGER NOT NULL,
    state TEXT NOT NULL, response TEXT NOT NULL DEFAULT '',
    input_tokens INTEGER NOT NULL DEFAULT 0, cached INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL DEFAULT 0, spent INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(run,id))""")
  discard result.rows("""CREATE TABLE IF NOT EXISTS events (
    seq INTEGER PRIMARY KEY, run TEXT NOT NULL REFERENCES runs(id), time TEXT NOT NULL,
    kind TEXT NOT NULL, data TEXT NOT NULL)""")

template transaction*(s: Store; body: untyped) =
  discard s.rows("BEGIN IMMEDIATE")
  var committed = false
  try:
    body
    discard s.rows("COMMIT")
    committed = true
  finally:
    if not committed: discard s.rows("ROLLBACK")

proc configureLimit*(s: Store; amount: int64) =
  require(amount in 0..1_000_000_000'i64, "Plafond global invalide")
  s.transaction:
    discard s.rows("INSERT OR IGNORE INTO limits VALUES(1,?)", $amount)
    require(parseBiggestInt(s.rows("SELECT ceiling FROM limits")[0][0]) == amount,
      "Le plafond de cet espace est déjà fixé")

proc event*(s: Store; run, kind: string; data: JsonNode) =
  discard s.rows("INSERT INTO events(run,time,kind,data) VALUES(?,?,?,?)", run, $now().utc, kind, $data)

proc latest*(s: Store; project: string): string =
  let found = s.rows("SELECT id FROM runs WHERE project=? AND state='done' ORDER BY rowid DESC LIMIT 1",project)
  if found.len > 0: found[0][0] else: ""

proc admit*(s: Store; r: Request; fingerprint, payload, parent: string): string =
  require(identifier(r.project) and identifier(r.command), "Identifiant de projet ou de commande invalide")
  require(r.limit in 0..1_000_000_000'i64, "Budget de mission invalide")
  let id = digest(r.project & ":" & r.command)[0..23]
  s.transaction:
    let old = s.rows("SELECT fingerprint FROM runs WHERE id=?", id)
    if old.len > 0:
      require(old[0][0] == fingerprint, "Conflit d'idempotence")
    else:
      if r.draftId.len > 0:
        # A concurrent editor or publication may have advanced during snapshot().
        require(s.latest(r.project) == parent and s.rows("""SELECT 1 FROM studio_drafts_v1
          WHERE id=? AND project=? AND run=? AND revision=?""",
          r.draftId, r.project, r.targetRun, r.revision).len == 1, "Provenance périmée avant admission")
      discard s.rows("""INSERT INTO runs(id,project,command,fingerprint,request,state,ceiling,parent_release)
        VALUES(?,?,?,?,?,'saved',?,?)""", id, r.project, r.command, fingerprint, payload, $r.limit, parent)
      s.event(id,"accepted", %*{"project":r.project,"prompt":r.prompt})
  id

proc runRow*(s: Store; id: string): seq[string] =
  let v = s.rows("SELECT project,request,state,stop,epoch,plan,receipt,parent_release FROM runs WHERE id=?", id)
  require(v.len == 1, "Mission inconnue : " & id)
  v[0]

proc epoch*(s: Store; run: string): string = s.runRow(run)[4]

proc claim*(s: Store; run: string): string =
  s.transaction:
    discard s.rows("UPDATE runs SET epoch=epoch+1,stop='' WHERE id=?",run)
    result = s.epoch(run)

proc stage*(s: Store; run, kind: string; data: JsonNode = newJObject()) =
  s.transaction:
    discard s.rows("UPDATE runs SET state=? WHERE id=?",kind,run)
    s.event(run,kind,data)

proc stop*(s: Store; run, action: string) =
  s.transaction:
    let r = s.runRow(run)
    require(r[2] notin ["done","cancelled","needs_input"], "Mission terminale")
    discard s.rows("UPDATE runs SET stop=? WHERE id=?",action,run)
    s.event(run,action & "_requested",newJObject())

proc reserve*(s: Store; run, id, epoch, fingerprint: string; upper: int64): string =
  s.transaction:
    let old = s.rows("SELECT fingerprint,state,response FROM effects WHERE run=? AND id=?",run,id)
    if old.len > 0:
      require(old[0][0] == fingerprint, "Rejeu incompatible de l'effet " & id)
      require(old[0][1] == "settled", "Issue fournisseur inconnue pour " & id & ". Rapprochement nécessaire.")
      result = old[0][2]
    else:
      let r = s.runRow(run)
      require(r[3].len == 0 and r[4] == epoch, "Mandat suspendu ou périmé")
      let used = """COALESCE(SUM(spent + CASE WHEN state='unknown' THEN reserve ELSE 0 END),0)"""
      let total = parseBiggestInt(s.rows("SELECT " & used & " FROM effects")[0][0])
      let runTotal = parseBiggestInt(s.rows("SELECT " & used & " FROM effects WHERE run=?",run)[0][0])
      let budget = s.rows("SELECT ceiling FROM limits WHERE id=1")
      let local = parseBiggestInt(s.rows("SELECT ceiling FROM runs WHERE id=?",run)[0][0])
      require(budget.len > 0 and upper <= parseBiggestInt(budget[0][0]) - total and upper <= local - runTotal,
        "Budget insuffisant avant envoi")
      discard s.rows("INSERT INTO effects(run,id,epoch,fingerprint,reserve,state) VALUES(?,?,?,?,?,'unknown')",
        run,id,epoch,fingerprint,$upper)
      s.event(run,"model_dispatched", %*{"effect": id,"reservedMicroUsd": $upper})

proc settle*(s: Store; run, id, response: string; input, cached, output, cost: int64) =
  s.transaction:
    discard s.rows("""UPDATE effects SET state='settled',response=?,input_tokens=?,cached=?,
      output_tokens=?,spent=? WHERE run=? AND id=? AND state='unknown'""",
      response,$input,$cached,$output,$cost,run,id)
    require(sqlite3_changes(s.db) == 1, "Effet déjà réglé")
    s.event(run,"model_settled", %*{"effect":id,"input": input,"cached":cached,"output":output,"microUsd": $cost})

proc verifyChecks(checks: JsonNode; plan: Plan; oracle: seq[Probe]; phase: string;
                  generated, independent: bool) =
  require(checks != nil and checks.kind == JArray,"Liste de contrôles absente")
  var index = 0
  proc take(origin, name: string; expected: int): JsonNode =
    require(index < checks.len,"Contrôle manquant")
    result = checks[index]
    inc index
    require(result.kind == JObject and result.getOrDefault("origin") == %origin and
      result.getOrDefault("phase") == %phase and result.getOrDefault("case") == %name and
      result.getOrDefault("ok") == %true and result.getOrDefault("exit") == %expected and
      result.getOrDefault("expectedExit") == %expected and
      provesExit(result.getOrDefault("observation"),bubblewrap,expected),
      "Terminaison non prouvée : " & phase & "/" & name)

  proc verify(probes: seq[Probe]; origin: string) =
    for probe in probes:
      for i,step in probe.steps:
        let c = take(origin,probe.name,step.exitCode)
        let graphical = plan.profile == "desktop" and step.args == @["--nf-smoke"]
        require(not graphical or step.exitCode == 0,"Statut du lanceur graphique ambigu")
        let warningsAllowed = origin == "plan" and graphical and step.stderr.len == 0 and
          step.expected.strip == "NF_UI_READY" and step.exitCode == 0
        require(c["observation"]["deadlineMs"] == %10000 and
          c.getOrDefault("step") == %(i+1) and c.getOrDefault("args") == %step.args and
          c.getOrDefault("stdoutSha256") == %digest(step.expected) and
          c["observation"]["stdout"]["bytes"] == %step.expected.len and
          (warningsAllowed or (c.getOrDefault("stderrSha256") == %digest(step.stderr) and
          c["observation"]["stderr"]["bytes"] == %step.stderr.len)), "Sorties non prouvées")

  if generated:
    verify(plan.probes,"plan")
    if plan.profile == "desktop":
      let smoke = take("host","native-window",0)
      require(smoke["observation"]["deadlineMs"] == %12000 and
        smoke.getOrDefault("stdout").getStr.strip == "NF_UI_READY","Lancement graphique absent")
  if independent: verify(oracle,"oracle")
  require(index == checks.len,"Contrôle surnuméraire")

proc verifyProof(receipt: JsonNode; row: seq[string]) =
  let proof = receipt.getOrDefault("proof")
  require(receipt.getOrDefault("proofVersion") == %1 and proof != nil and proof.kind == JObject,
          "Preuve d'exécution v1 requise")
  require(provesExit(proof.getOrDefault("compiled"),bubblewrap,0) and
          provesExit(proof.getOrDefault("pack"),direct,0) and
          provesExit(proof.getOrDefault("extract"),direct,0),"Préparation non prouvée")
  let plan = decodePlan(parseJson(row[5]),"auto")
  let external = parseJson(row[1]).getOrDefault("oracle")
  require(plan.question.len == 0 and external != nil and external.kind == JArray, "Contrat absent")
  let oracle = if external.len == 0: @[] else: decodeProbes(external)
  verifyChecks(proof.getOrDefault("candidate"),plan,oracle,"candidate",true,true)
  verifyChecks(proof.getOrDefault("generated"),plan,oracle,"release",true,false)
  verifyChecks(proof.getOrDefault("independent"),plan,oracle,"release",false,true)

proc seal*(s: Store; run, epoch, parent: string; receipt: JsonNode) =
  require(receipt["run"].getStr() == run and receipt["archiveSha256"].getStr().len == 64 and
    receipt["manifestSha256"].getStr().len == 64 and receipt["content"].len > 0,
    "Identité de livraison incomplète")
  verifyProof(receipt,s.runRow(run))
  s.transaction:
    let row = s.runRow(run)
    require(row[3].len == 0 and row[4] == epoch and row[2] == "packaging", "Clôture périmée")
    require(s.rows("SELECT id FROM effects WHERE run=? AND state='unknown'",run).len == 0, "Coût à rapprocher")
    let prior = s.rows("SELECT id FROM runs WHERE project=? AND state='done' ORDER BY rowid DESC LIMIT 1",row[0])
    require((if prior.len == 0: "" else: prior[0][0]) == parent, "La pointe du projet a changé")
    discard s.rows("UPDATE runs SET state='done',receipt=? WHERE id=?",$receipt,run)
    s.event(run,"done",receipt)

proc inspect*(s: Store; run: string): JsonNode =
  let r = s.runRow(run)
  result = %*{"run":run,"project":r[0],"status":r[2],"stop":r[3],"epoch":r[4],"events":newJArray(),"usage":newJArray()}
  if r[5].len > 0: result["plan"] = parseJson(r[5])
  if r[6].len > 0: result["receipt"] = parseJson(r[6])
  for e in s.rows("SELECT seq,time,kind,data FROM events WHERE run=? ORDER BY seq",run):
    result["events"].add %*{"seq":parseBiggestInt(e[0]),"time":e[1],"kind":e[2],"data":parseJson(e[3])}
  for e in s.rows("SELECT id,state,reserve,spent,input_tokens,cached,output_tokens FROM effects WHERE run=? ORDER BY rowid",run):
    result["usage"].add %*{"effect":e[0],"status":e[1],"reserveMicroUsd":e[2],"spentMicroUsd":e[3],
      "input":parseInt(e[4]),"cached":parseInt(e[5]),"output":parseInt(e[6])}

proc flock(fd, operation: cint): cint {.cdecl, importc, header:"<sys/file.h>".}
proc lockRun*(s: Store; run: string): cint =
  require(s.runRow(run).len > 0, "Mission absente")
  let folder = s.root / "runs" / run
  createDir(folder)
  result = posix.open((folder / "owner.lock").cstring, O_CREAT or O_RDWR or O_CLOEXEC, Mode(0o600))
  require(result >= 0, "Verrou inaccessible")
  if flock(result, 2 or 4) != 0:
    discard posix.close(result)
    raise newException(Invalid, "Mission déjà active")
proc unlock*(fd: cint) = discard posix.close(fd)
