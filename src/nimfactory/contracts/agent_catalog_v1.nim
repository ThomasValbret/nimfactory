## Pure versioned catalogue contract. Route candidates are NOT certificates.
import std/[algorithm, json, strutils]
import ./[agent_contract_v1, canonical, errors, validate]

const AgentCatalogSchemaV1* = "nimfactory.agent-catalog/1.0"
const AgentCatalogRoutesV1* = ["direct", "planner", "reviser", "coder.edit",
  "coder.create", "coder.verify", "specialist.ro"]

type
  AgentCatalogEntryV1* = object
    profile*: AgentProfileContractV1
    state*, route*: string
    blockers*: seq[string]
  AgentCatalogV1* = object
    version*: string
    entries*: seq[AgentCatalogEntryV1]
  AgentCatalogPreviewV1* = object
    envelopeCompatible*: bool
    routeCandidate*: bool
    reason*: string
    entry*: AgentCatalogEntryV1
    catalogFingerprint*, profileFingerprint*: string

proc catalogInvalid(msg: string) {.noreturn.} =
  raise newFactoryError(fecValidationFailed, msg, phase = "agent_catalog_v1")

proc entryOrder(a, b: AgentCatalogEntryV1): int =
  result = cmp(a.profile.id, b.profile.id)
  if result == 0: result = cmp(a.profile.version, b.profile.version)

proc parseAgentCatalogV1*(raw: string): AgentCatalogV1 =
  let j = parseJsonStrict(raw)
  requireObject(j, "agent_catalog")
  rejectUnknownKeys(j, ["schema", "version", "entries"], "agent_catalog")
  acceptSchema(requireTrimmedId(j, "schema"), AgentCatalogSchemaV1)
  result.version = requireTrimmedId(j, "version")
  requireField(j, "entries", {JArray})
  if j["entries"].len == 0: catalogInvalid("empty catalogue")
  for item in j["entries"]:
    requireObject(item, "entry")
    rejectUnknownKeys(item, ["profile", "state", "route", "blockers"], "entry")
    requireField(item, "profile", {JObject})
    requireStringField(item, "route")
    var entry = AgentCatalogEntryV1(
      profile: parseAgentProfileV1($item["profile"]),
      state: requireTrimmedId(item, "state"),
      route: item["route"].getStr,
      blockers: requireStringSeqField(item, "blockers"))
    case entry.state
    of "route_candidate":
      if entry.route notin AgentCatalogRoutesV1:
        catalogInvalid("unknown route: " & entry.route)
      if entry.route != entry.profile.id:
        catalogInvalid("profile/route mismatch: " & entry.profile.id)
    of "planned":
      if entry.route.len != 0: catalogInvalid("planned profile cannot expose a route")
    else:
      catalogInvalid("unsupported catalogue state: " & entry.state)
    if entry.blockers.len == 0: catalogInvalid("unqualified entry needs explicit blockers")
    var seen: seq[string] = @[]
    for blocker in entry.blockers:
      if blocker.len == 0 or blocker != blocker.strip() or blocker in seen:
        catalogInvalid("invalid or duplicate blocker")
      seen.add(blocker)
    entry.blockers.sort()
    for previous in result.entries:
      if previous.profile.id == entry.profile.id and previous.profile.version == entry.profile.version:
        catalogInvalid("duplicate profile identity: " & entry.profile.id & "/" & entry.profile.version)
    result.entries.add(entry)
  result.entries.sort(entryOrder)

proc agentCatalogToJsonV1*(catalog: AgentCatalogV1): JsonNode =
  var sorted: seq[AgentCatalogEntryV1] = @[]
  for entry in catalog.entries: sorted.add(entry)
  sorted.sort(entryOrder)
  var entries = newJArray()
  for entry in sorted:
    var blockers: seq[string] = @[]
    for blocker in entry.blockers: blockers.add(blocker)
    blockers.sort()
    entries.add(%*{"profile": agentProfileToJsonV1(entry.profile),
      "state": entry.state, "route": entry.route, "blockers": blockers})
  %*{"schema": AgentCatalogSchemaV1, "version": catalog.version, "entries": entries}

proc agentCatalogFingerprintV1*(catalog: AgentCatalogV1): string =
  canonical.sha256Hex(canonicalJson(agentCatalogToJsonV1(catalog)))

proc lookupAgentProfileV1*(catalog: AgentCatalogV1; id, version: string):
    tuple[found: bool, entry: AgentCatalogEntryV1] =
  ## Exact identity only. No fallback to latest, aliases or other routes.
  if id.len == 0 or version.len == 0: return
  for entry in catalog.entries:
    if entry.profile.id == id and entry.profile.version == version:
      if result.found: return (false, AgentCatalogEntryV1())
      result = (true, entry)

proc previewAgentCompositionV1*(catalog: AgentCatalogV1;
    composition: AgentCompositionV1): AgentCatalogPreviewV1 =
  ## Metadata inspection, not authorization or a registry of executable tools.
  var validated: AgentCatalogV1
  try:
    validated = parseAgentCatalogV1($agentCatalogToJsonV1(catalog))
  except CatchableError as e:
    result.reason = "invalid_catalog: " & e.msg
    return
  result.catalogFingerprint = agentCatalogFingerprintV1(validated)
  let found = lookupAgentProfileV1(validated, composition.profileId, composition.profileVersion)
  if not found.found:
    result.reason = "profile_not_found"
    return
  result.entry = found.entry
  result.profileFingerprint = agentProfileFingerprintV1(found.entry.profile)
  let denied = admitAgentCompositionV1(found.entry.profile, composition)
  if denied.len > 0:
    result.reason = denied
    return
  result.envelopeCompatible = true
  result.routeCandidate = found.entry.state == "route_candidate"
  result.reason = if result.routeCandidate: "qualification_required" else: "profile_planned"

proc agentCatalogPreviewToJsonV1*(p: AgentCatalogPreviewV1): JsonNode =
  %*{"schema": "nimfactory.agent-catalog-preview/1.0",
    "envelope_compatible": p.envelopeCompatible, "route_candidate": p.routeCandidate,
    "execution_authorized": false, "reason": p.reason,
    "profile_id": p.entry.profile.id, "profile_version": p.entry.profile.version,
    "catalog_fingerprint": p.catalogFingerprint, "profile_fingerprint": p.profileFingerprint,
    "route": p.entry.route, "blockers": p.entry.blockers}
