import std/[json, strutils]
import nimfactory/project/[types, catalog_memory, agent_knowledge]
import nimfactory/contracts/[agent_skills, agent_capabilities, checks, ids]

var doc = ProjectDoc(projectId: "p")
var cat = emptyCatalog("p")
discard recordFact(cat, "project", "python parser", "uses ast", "receipt-1")
discard recordFact(cat, "project", "python parser", "uses ast", "receipt-1")
discard recordFact(cat, "project", "python cache", "enabled", "receipt-2")
discard recordFact(cat, "project", "python cache", "disabled", "receipt-3")
discard recordFact(cat, "recipe", "python foreign", "not project", "receipt-4")
discard recordFact(cat, "project", "python stale", "old", "tree:old")
discard recordFact(cat, "project", "python secret.txt", "excluded", "receipt-5")
discard recordFact(cat, "project", "unrelated", "garden", "receipt-6")
let old = recordConvention(cat, "verified", "python retired", "legacy", "", 0, "receipt-7")
discard invalidateConvention(cat, old.conventionId, "obsolete")
storeCatalog(doc, cat)
let selected = selectProjectKnowledge(doc, "python parser cache", "current", @["secret.txt"])
doAssert selected.fragments.len == 1
doAssert "uses ast" in selected.fragments[0].content
let receipt = $selected.receipt
for reason in ["duplicate", "contradiction", "scope_mismatch", "stale_tree", "excluded_path", "irrelevant", "inactive"]:
  doAssert reason in receipt, receipt
doAssert selectProjectKnowledge(doc, "python parser", "current", maxTokens = 1).fragments.len == 0
var foreign = doc
foreign.projectId = "other"
doAssert selectProjectKnowledge(foreign, "python", "current").fragments.len == 0
var tampered = doc
tampered.catalogMemory = doc.catalogMemory.copy()
tampered.catalogMemory["facts"][0]["value"] = %"invented"
doAssert selectProjectKnowledge(tampered, "python", "current").fragments.len == 0

let skills = factorySkills()
doAssert skills.len >= 4
let skill = skillDescriptor(skills[0])
doAssert skill.kind == ckSkill and skill.revision.len == 64
let missing = resolveCapabilities([skill], [CapabilityRequest(id: skill.id, required: true)], CapabilityPolicy())
doAssert not missing.ok
echo "agent_knowledge: ok"

block observedChecksOnly:
  let hash = repeat("a", 64)
  var project = ProjectDoc(projectId: "learn", acceptedTreeHash: hash)
  let tid = treeId("tree-sha256-" & hash)
  let passed = CheckResult(checkId: checkId("file_exists:parser.py"),
    status: csExecuted, outcome: coPass, treeRef: tid, observation: artifactRef("obs-1"))
  var failed = passed
  failed.checkId = checkId("file_exists:missing.py")
  failed.outcome = coFail
  var deferred = passed
  deferred.checkId = checkId("file_exists:deferred.py")
  deferred.status = csDeferred
  var stale = passed
  stale.checkId = checkId("file_exists:stale.py")
  stale.treeRef = treeId("tree-sha256-other")
  var shell = passed
  shell.checkId = checkId("shell:echo secret")
  doAssert learnVerifiedChecks(project, hash, [passed, failed, deferred, stale, shell]) == 1
  doAssert learnVerifiedChecks(project, hash, [passed]) == 0
  let saved = loadCatalogFromDoc(project)
  doAssert saved.facts.len == 1
  let admitted = selectProjectKnowledge(project, "parser.py", hash)
  doAssert admitted.fragments.len == 1
  doAssert "obs-1" in admitted.fragments[0].content
  doAssert selectProjectKnowledge(project, "parser.py", repeat("b", 64)).fragments.len == 0
  echo "learn_verified_checks: ok"
