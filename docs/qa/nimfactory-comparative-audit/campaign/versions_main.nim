# Appel public aux fonctions de livraison. Aucun raccordement à un modèle.
import std/[json,os]
import nimfactory/project/[types,local_delivery,tree_id]
let root = paramStr(1)
let cand = paramStr(2)
let oracle = paramStr(3)
let mode = paramStr(4)
var log = newJObject()
try:
  var doc = ProjectDoc(cwd: root)
  if mode == "dirty":
    captureDeliveryBase(doc)
    log["baseCaptured"] = %true
  let state = inspectCandidateTree(doc, cand, root)
  log["inspected"] = %($state.seal)
  log["diffCount"] = %state.diffs.len
  let preview = previewCandidateTree(state,oracle)
  log["preview"] = %($preview.seal)
  log["previewOk"] = %preview.preview.ok
  log["previewOracle"] = %preview.preview.oracleOutput
  if mode == "stale":
    writeFile(cand/"shift.txt","77\n")
  if mode == "mode":
    log["modeHashBefore"] = %treeFingerprint(cand)
    setFilePermissions(cand/"shift.txt",getFilePermissions(cand/"shift.txt")+{fpUserExec})
    log["modeHashAfter"] = %treeFingerprint(cand)
  let accepted = acceptCandidateTree(preview)
  log["accepted"] = %($accepted.seal)
  if mode == "collision": writeFile(root/"shift.txt","22\n")
  if mode == "oracle": writeFile(oracle,"pass\n")
  let delivered = deliverLocalTree(accepted,root,"audit-delivery")
  log["delivery"] = %($delivered.seal)
  log["head"] = %delivered.deliveredCommit
  log["destination"] = delivered.userProtections{"destination_proof"}
  if mode in ["rollback","owner","head"]:
    if mode == "owner": writeFile(root/"shift.txt","40\n")
    if mode == "head":
      let extra = gitCapture(root,["commit","--allow-empty","-m","external revision"])
      log["externalCommit"] = %extra.exitCode
    let undone = rollbackLocalDelivery(delivered,root)
    log["rollback"] = %($undone.seal)
except CatchableError as err:
  log["refused"] = %err.msg
echo $log
