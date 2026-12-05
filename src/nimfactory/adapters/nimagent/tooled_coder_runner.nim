## Composition-side binding for the M9 Lot 2 tooled coder.
## Owns NimAgent adapter imports so project/ stays pure.

import nimfactory/contracts/ports
import nimfactory/agents/profile_catalog
import nimfactory/project/coder_step
import ./agent_builder
import ./work_tool_catalog

proc bindAndRunTooledAgent*(
    agentBuilder: AgentBuilderPort;
    candidateRoot: string;
    scopeFiles: seq[string];
    needsCreate: bool;
    shellCriteria: seq[string];
    spec: AgentSpec;
    host: HostServices;
    prompt: string;
    systemOverride: string;
    resumeKind: string
): AgentResult =
  let expected = chooseCoderProfileV1(needsCreate, shellCriteria.len > 0)
  if spec.profileId != expected.profileId or spec.profileVersion != expected.version or
      spec.instanceId.len == 0:
    return AgentResult(ok: false, status: "profile_admission_denied",
      stopReason: "profile_admission_denied", error: "coder route requires exact host-selected profile",
      candidateTree: candidateRoot, resumeKind: resumeKind,
      costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  let parent = NimagentAgentBuilder(agentBuilder)
  # Candidate-scoped tool registry: no stale workspace closures or cached
  # authorizations from another task. Broker and ledger remain shared.
  let builder = newNimagentAgentBuilder(broker = parent.broker,
    workspaceRoot = candidateRoot, defaultMaxMicroUsdPerSend = parent.defaultMaxMicroUsdPerSend)
  let approved = criteriaToApprovedCommands(shellCriteria, ".")
  registerCandidateWorkTools(
    builder, candidateRoot, scopeFiles, needsCreate, approved,
    excludedPaths = spec.excludedPaths)
  runTooledCoder(
    builder, spec, host, prompt, systemOverride, candidateRoot,
    resumeKind = resumeKind)

proc defaultTooledAgentRunner*(): TooledAgentRunner =
  ## Closure suitable for ProjectRequest.tooledAgentRun / TooledCoderRequest.runAgent.
  bindAndRunTooledAgent
