import std/[json, os, parseopt, strutils, sysrand]
import nf2/[contracts,store,engine,drafts]

const Help = """NimFactory 2
  nf init --root:DIR --limit:MICRO_USD
  nf build --root:DIR --project:ID --prompt:TEXT [--profile:auto|nim|desktop|python|node|go]
           [--command:ID] [--budget:MICRO_USD] [--oracle:FILE] [--import:DIR] [--workflow:FILE] [--replay:FILE]
  nf amend --root:DIR --run:ID --prompt:TEXT [--command:ID] [--budget:MICRO_USD] [--oracle:FILE]
  nf inspect|resume|pause|cancel --root:DIR --run:ID
  nf export --root:DIR --run:ID --dest:DIR
  nf list|budget --root:DIR
  nf source --root:DIR --run:ID
"""
proc randomId(): string =
  for b in urandom(8): result.add toHex(b).toLowerAscii()

proc main(): int =
  if paramCount() == 0 or paramStr(1) in ["--help","help","-h"]:
    stdout.write Help
    return 0
  let action = paramStr(1)
  var root = getEnv("NF2_ROOT",getCurrentDir()/".nf2")
  var r = Request(profile:"auto",command:randomId())
  var run,dest: string
  var limit = -1'i64
  var opt = initOptParser(commandLineParams()[1..^1])
  for kind,key,value in opt.getopt():
    require(kind in {cmdLongOption,cmdShortOption} and value.len > 0,"Option invalide : " & key)
    case key
    of "root": root = value
    of "project": r.project = value
    of "command": r.command = value
    of "prompt":
      r.promptFile = ""
      r.prompt = value
    of "prompt-file":
      r.prompt = ""
      r.promptFile = value
    of "draft": r.draftId = value
    of "revision": r.revision = value
    of "draft-plan":
      require(value == "yes", "Option draft-plan invalide")
      r.useDraftPlan = true
    of "profile": r.profile = value
    of "oracle": r.oracle = value
    of "workflow": r.workflow = value
    of "replay": r.script = value
    of "import": r.base = value
    of "budget": r.limit = parseBiggestInt(value)
    of "limit": limit = parseBiggestInt(value)
    of "run": run = value
    of "dest": dest = value
    else: raise newException(Invalid,"Option inconnue : " & key)
  let s = openStore(root)
  defer: s.close()
  r.targetRun = run
  if r.draftId.len > 0 or r.revision.len > 0 or r.useDraftPlan:
    require(action in ["build","amend"] and r.draftId.len > 0 and r.revision.len > 0 and
            r.project.len > 0 and (action == "build" or not r.useDraftPlan), Provenance)
  if run.len > 0 and r.project.len > 0:
    discard s.owner(r.project, run)
  var response = newJObject()
  case action
  of "init":
    s.configureLimit(limit)
    response = %*{"status":"ready","limitMicroUsd": $limit,"root":s.root}
  of "build","amend":
    var parent = ""
    var inherited: JsonNode
    if action == "amend":
      let original = s.runRow(run)
      require(original[2] in ["done","needs_input"],"Mission à amender non admissible")
      r.project = original[0]
      parent = if original[2] == "done": run else: original[7]
      let prior = parseJson(original[1])
      inherited = prior
      if r.profile == "auto": r.profile = prior["profile"].getStr()
    elif r.base.len == 0:
      let prior = s.rows("SELECT parent_release FROM runs WHERE project=? AND command=?",r.project,r.command)
      parent = if prior.len > 0: prior[0][0] else: s.latest(r.project)
    else:
      parent = s.latest(r.project)
    let id = s.saveRequest(r,parent,inherited)
    response = s.execute(id)
  of "inspect": response = s.inspect(run)
  of "resume": response = s.execute(run,true)
  of "pause","cancel":
    s.stop(run,action)
    response = s.inspect(run)
  of "export":
    require(dest.len > 0,"Destination de l'export requise")
    response = s.exported(run,dest)
  of "source":
    let row = s.runRow(run)
    require(row[2] == "done","Sources disponibles après livraison")
    response = %*{"run":run,"sourceDir":s.root/"runs"/run/"published/source"}
  of "list":
    response["runs"] = newJArray()
    for row in s.rows("SELECT id,project,state FROM runs ORDER BY rowid DESC"):
      response["runs"].add %*{"run":row[0],"project":row[1],"status":row[2]}
  of "budget":
    let totals = s.rows("""SELECT count(*),coalesce(sum(spent),0),
      coalesce(sum(CASE WHEN state='unknown' THEN reserve ELSE 0 END),0),
      coalesce(sum(input_tokens),0),coalesce(sum(cached),0),coalesce(sum(output_tokens),0)
      FROM effects""")[0]
    response = %*{"sends":parseInt(totals[0]),"spentMicroUsd":totals[1],"reservedMicroUsd":totals[2],
      "input":parseInt(totals[3]),"cached":parseInt(totals[4]),"output":parseInt(totals[5])}
  else: raise newException(Invalid,"Commande inconnue : " & action)
  echo $response
  if action in ["build","amend","resume"] and response["status"].getStr() != "done": return 3
  0

try: quit main()
except CatchableError as err:
  stderr.writeLine(err.msg)
  quit 2
