## A private database copy made by c02_v21.py, containing a real verified run.
import std/[json, os]
import ../src/nf2/[store,contracts]

let db = openStore(paramStr(1))
let run = paramStr(2)
let row = db.runRow(run)
let valid = parseJson(row[6])
doAssert row[2] == "done" and valid["proofVersion"].getInt == 1
discard db.rows("UPDATE runs SET state='packaging',receipt='' WHERE id=?",run)
proc reject(name: string; receipt: JsonNode) =
  var rejected = false
  try: db.seal(run,row[4],row[7],receipt)
  except Invalid: rejected = true
  doAssert rejected and db.runRow(run)[2] == "packaging" and db.runRow(run)[6] == ""
  echo "C02-E05 rejected ",name

for phase in ["candidate","generated","independent"]:
  for defect in ["expiry","truncated","provenance","missing","size","cause","raw","cleaned","comparison","deadline","signal","layer"]:
    let copy = valid.copy()
    let item = copy["proof"][phase][if phase == "independent": 0 else: 1]
    doAssert item["ok"].getBool
    let obs = item["observation"]
    case defect
    of "expiry": obs["expired"] = %true
    of "truncated": obs["stdout"]["truncated"] = %true
    of "provenance": obs.delete("sandboxStatus")
    of "missing": item.delete("observation")
    of "size": obs["stderr"]["bytes"] = %12
    of "cause": obs["cause"] = %"expired"
    of "deadline": obs["deadlineMs"] = %30000
    of "layer": obs["layer"] = %"direct"
    of "signal": obs["signal"] = %15
    of "raw": obs["rawStatus"] = %0
    of "cleaned": obs["cleaned"] = %false
    of "comparison": item["stdoutSha256"] = %"different"
    else: doAssert false
    reject(phase & "/" & defect,copy)
for key in ["compiled","pack","extract"]:
  let copy = valid.copy()
  copy["proof"][key]["cause"] = %"infrastructure"
  reject(key,copy)
let old = valid.copy()
old.delete("proofVersion")
reject("historical",old)
db.seal(run,row[4],row[7],valid)
doAssert db.runRow(run)[2] == "done"
db.close()
echo "C02-E05 accepted original complete proof"
