import std/[json, os, tempfiles]
import ../src/nf2/[contracts,store]

let root = createTempDir("nf2-test-store-","")
let database = openStore(root)
try:
  database.configureLimit(1)
  let run = database.admit(Request(project:"test",command:"c1",limit:1),"fingerprint","{}","")
  let token = database.claim(run)
  let stale = database.claim(run)
  doAssert token != stale
  proc refused(body: proc()) =
    try:
      body()
      doAssert false
    except Invalid:
      discard
  refused(proc() = discard database.reserve(run,"old",token,"request",1))
  doAssert database.reserve(run,"once",stale,"request",1) == ""
  refused(proc() = discard database.reserve(run,"once",stale,"request",1))
  refused(proc() = discard database.reserve(run,"other",stale,"request",1))
  database.settle(run,"once","response",1,0,1,1)
  doAssert database.reserve(run,"once",stale,"request",1) == "response"
  refused(proc() = discard database.reserve(run,"once",stale,"other-request",1))
  refused(proc() = discard database.reserve(run,"other",stale,"request",1))
  refused(proc() = discard database.admit(Request(project:"test",command:"c1",limit:0),"other","{}",""))
  doAssert database.inspect(run)["usage"].len == 1
  echo "STORE_OK unknown remains reserved, terminal replay, stale lease, immutable command"
finally:
  database.close()
  removeDir(root)
