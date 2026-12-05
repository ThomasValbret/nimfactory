import std/[json, strutils]
import nimfactory/project/[types, catalog_memory, agent_knowledge]
import nimfactory/contracts/[agent_skills, agent_capabilities]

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
