## Use SDK's normal context admission and compaction, not a parallel prompt loop.
import nimagent
import nimagent/context/[contributors, prepared_sources]
import ../../contracts/[agent_skills, agent_capabilities, context, ids]

proc knowledgeContributor(id: string; sources: seq[PreparedSource];
    required: bool; ceiling, reserve, sourceBudget: int): ContextContributor =
  var cache: PreparedSources
  ContextContributor(id: id, maxContextTokens: ceiling, reservedOutputTokens: reserve,
    collect: proc(active: Agent): FragmentContribution =
      result = cache.prepareSources(id, sources)
      result.requireComplete = required
      result.maxTokens = sourceBudget
      result.priority = if required: 100 else: 0)

proc knowledgeContributors*(fragments: seq[context.Fragment]; skills: seq[FactorySkill];
    resolution: CapabilityResolution; ceiling, reserve: int): seq[ContextContributor] =
  var memories, requiredSkills, optionalSkills: seq[PreparedSource]
  for frag in fragments:
    if frag.kind == fkMemory and frag.content.len > 0 and ($frag.contentRef).len > 0:
      memories.add(PreparedSource(uri: $frag.contentRef, text: frag.content))
  for skill in skills:
    let source = PreparedSource(uri: "factory-skill/" & skill.id & "/v" & skill.version,
      text: skill.content)
    var required = false
    for decision in resolution.decisions:
      if decision.request.id == "skill:" & skill.id: required = decision.request.required
    if required: requiredSkills.add(source)
    else: optionalSkills.add(source)
  if requiredSkills.len > 0:
    result.add(knowledgeContributor("factory-required-skills", requiredSkills, true, ceiling, reserve, 1024))
  if optionalSkills.len > 0:
    result.add(knowledgeContributor("factory-optional-skills", optionalSkills, false, ceiling, reserve, 512))
  if memories.len > 0:
    result.add(knowledgeContributor("factory-project-memory", memories, false, ceiling, reserve, 512))
