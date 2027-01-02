import std/[os, tempfiles]
import ../src/nf2/[contracts, drafts, store]

template refused(action: untyped) =
  block:
    var denied = false
    try: action
    except Invalid: denied = true
    doAssert denied

let root = createTempDir("c01-model-", "")
let db = openStore(root / "one")
let other = openStore(root / "two")
try:
  let alpha = db.owner("alpha","")
  let beta = db.owner("beta","")
  var a = db.loadDraft(alpha)
  var b = db.loadDraft(beta)
  doAssert a.id != b.id
  refused: discard other.loadDraft(beta)
  refused: beta.checkSelection(db.root,"alpha","")
  let job = Pending(origin:beta,epoch:1,command:"result")
  doAssert job.follow(beta,1)
  doAssert not job.follow(alpha,1)
  doAssert not job.follow(beta,3)
  echo "C01-M01 owner, workspace, late result and return to origin OK"
  db.persist(a, Editor(prompt:"a",budget:"0"))
  db.persist(b, Editor(prompt:"b",budget:"0",code:"beta",workflow:"unfinished"))
  var stale = db.loadDraft(beta)
  let changed = Editor(prompt:"b2",budget:"0",code:"beta2")
  db.persist(b,changed)
  refused: db.persist(stale,Editor(prompt:"lost update"))
  doAssert stale.body.workflow == "unfinished" and db.loadDraft(beta).body == changed
  doAssert db.loadDraft(alpha).body.prompt == "a"
  let req = Request(project:"beta",draftId:b.id,revision: $b.revision)
  doAssert db.submitted(req,"") == changed
  refused: discard other.submitted(req,"")
  refused: discard db.submitted(Request(project:"alpha",draftId:b.id,revision: $b.revision),"")
  var advanced = db.loadDraft(beta)
  db.persist(advanced,Editor(prompt:"changed after freeze"))
  var command = req
  command.command = "beforeAdmission"
  refused: discard db.admit(command,"fingerprint","{}","")
  doAssert db.rows("SELECT id FROM runs").len == 0
  echo "C01-M02 durable buffers, concurrent save and cross-project reference OK"
finally:
  db.close()
  other.close()
  removeDir(root)
