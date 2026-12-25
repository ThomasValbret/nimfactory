## Campaign identity and controller state share the existing RunStore.
## This composition service never reclassifies or retries a started case.
import std/[json, os, strutils]
import nimfactory/contracts/[ports, errors, canonical]
import nimfactory/runtime/journal/run_store
import nimfactory/adapters/campaign_lock

const
  CampaignStateSchema* = "nimfactory.campaign-state/0.1"
  CampaignRunId* = "campaign:state"

type CampaignSession* = ref object
  store*: RunStore
  state*: JsonNode
  root*: string
  lock: CampaignLock
  identity: JsonNode
  revision: int
  closed: bool

proc requireObject(node: JsonNode; label: string) =
  if node.isNil or node.kind != JObject:
    raise newFactoryError(fecValidationFailed, label & " must be an object", phase = "campaign")

proc validateIdentity(identity: JsonNode) =
  requireObject(identity, "campaign identity")
  let id = identity{"campaign_id"}
  let fingerprint = identity{"fingerprint"}
  if id.isNil or id.kind != JString or id.getStr.strip.len == 0 or
      id.getStr != id.getStr.strip:
    raise newFactoryError(fecValidationFailed, "campaign identity requires campaign_id", phase = "campaign")
  if fingerprint.isNil or fingerprint.kind != JString or fingerprint.getStr.len != 64 or
      not fingerprint.getStr.allCharsInSet({'0'..'9', 'a'..'f', 'A'..'F'}):
    raise newFactoryError(fecValidationFailed, "campaign identity requires a SHA-256 fingerprint", phase = "campaign")
  discard canonicalJson(identity)

proc envelope(session: CampaignSession; state: JsonNode; revision: int): JsonNode =
  %*{"schema": CampaignStateSchema, "root": session.root,
     "identity": session.identity.copy(), "revision": revision, "state": state.copy()}

proc validateEnvelope(saved: JsonNode; root: string) =
  if saved.isNil or saved.kind != JObject or
      saved{"schema"}.getStr != CampaignStateSchema or
      saved{"root"}.getStr != root or
      saved{"identity"}.isNil or saved{"identity"}.kind != JObject or
      saved{"state"}.isNil or saved{"state"}.kind != JObject or
      saved{"revision"}.isNil or saved{"revision"}.kind != JInt or
      saved{"revision"}.getInt < 0:
    raise newFactoryError(fecStaleSnapshot,
      "campaign root or persisted state is invalid", phase = "campaign")
  validateIdentity(saved["identity"])

proc readCampaignState*(root: string): JsonNode =
  ## Inspection does not acquire the writer lock or initialize any campaign.
  ## RunStore returns one committed envelope, including its immutable identity.
  if root.len == 0 or root != root.strip or '\0' in root:
    raise newFactoryError(fecValidationFailed, "invalid campaign root", phase = "campaign")
  let absolute = absolutePath(normalizedPath(root))
  if not dirExists(absolute):
    raise newFactoryError(fecValidationFailed, "campaign root does not exist", phase = "campaign")
  let physical = expandFilename(absolute)
  let path = physical / "state.sqlite"
  if symlinkExists(path) or not fileExists(path):
    raise newFactoryError(fecValidationFailed,
      "campaign journal must be an existing file, not a symlink", phase = "campaign")
  let store = newReadonlySqliteRunStore(path)
  defer: store.close()
  if not store.hasRun(CampaignRunId):
    raise newFactoryError(fecStaleSnapshot, "campaign has no persisted state", phase = "campaign")
  result = store.getRunState(CampaignRunId)
  validateEnvelope(result, physical)

proc closeCampaignSession*(session: CampaignSession) =
  if session.isNil or session.closed: return
  try:
    if not session.store.isNil: session.store.close()
  finally:
    closeCampaignLock(session.lock)
    session.closed = true

proc openCampaignSession*(root: string; identity, initialState: JsonNode): CampaignSession =
  validateIdentity(identity)
  requireObject(initialState, "initial campaign state")
  let lock = acquireCampaignLock(root)
  result = CampaignSession(root: lock.root, lock: lock, identity: identity.copy())
  try:
    setFilePermissions(result.root, {fpUserRead, fpUserWrite, fpUserExec})
    let path = result.root / "state.sqlite"
    if symlinkExists(path):
      raise newFactoryError(fecValidationFailed, "campaign journal must not be a symlink", phase = "campaign")
    result.store = newSqliteRunStore(path)
    if result.store.hasRun(CampaignRunId):
      let saved = result.store.getRunState(CampaignRunId)
      validateEnvelope(saved, result.root)
      if canonicalJson(saved["identity"]) != canonicalJson(result.identity):
        raise newFactoryError(fecStaleSnapshot,
          "campaign identity, root or persisted state differs; automatic resume refused", phase = "campaign")
      result.revision = saved["revision"].getInt
      result.state = saved["state"].copy()
    else:
      # Return only after identity, root and initial state have been persisted.
      result.store.putRunState(CampaignRunId, envelope(result, initialState, 0))
      result.state = initialState.copy()
  except CatchableError:
    closeCampaignSession(result)
    raise

proc saveCampaignState*(session: CampaignSession; state: JsonNode) =
  if session.isNil or session.closed or session.store.isNil:
    raise newFactoryError(fecValidationFailed, "campaign session is closed", phase = "campaign")
  requireObject(state, "campaign state")
  if session.root != session.lock.root:
    raise newFactoryError(fecStaleSnapshot, "campaign root changed in memory", phase = "campaign")
  if session.revision == high(int):
    raise newFactoryError(fecValidationFailed, "campaign revision exhausted", phase = "campaign")
  let next = session.revision + 1
  # One RunStore update atomically replaces the whole state envelope. The OS
  # lock excludes every second campaign controller while this session is open.
  session.store.putRunState(CampaignRunId, envelope(session, state, next))
  session.revision = next
  session.state = state.copy()
