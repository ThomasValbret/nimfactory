## Normative v0.2 frugal context preparation contracts:
## ModelBinding, RepoMap, Fragment, PrepOrder, PreparationReceipt, Seed.
## Pure contract types and strict JSON codecs (std/* only).

import std/[json, strutils]
import ./ids
import ./errors
import ./validate
import ./provider_execution

const
  RepoMapSchema* = "nimfactory.repo-map/0.2"
  PrepOrderSchema* = "nimfactory.prep-order/0.2"
  SeedSchema* = "nimfactory.seed/0.2"

type
  ModelBinding* = object
    provider*: string
    model*: string
    baseUrl*: string
    temperature*: float
    maxTokens*: int
    generation*: ProviderExecutionOptions ## optional, preserves explicit zero/false values

  RepoMapEntry* = object
    path*: string
    language*: string
    symbols*: seq[string]
    byteSize*: int64
    estTokens*: int
    score*: float

  RepoMap* = object
    schema*: string
    rootRef*: SnapshotRef
    budgetTokens*: int
    usedTokens*: int
    truncated*: bool
    entries*: seq[RepoMapEntry]

  FragmentKind* = enum
    fkInstruction = "instruction"
    fkTask = "task"
    fkMemory = "memory"
    fkEvidence = "evidence"
    fkToolGuidance = "tool_guidance"

  Fragment* = object
    fragmentId*: FragmentId
    kind*: FragmentKind
    contentRef*: ArtifactRef
    content*: string
    derivation*: string
    coversRequirements*: seq[RequirementId]
    required*: bool
    estTokens*: int

  PrepOrder* = object
    schema*: string
    stage*: string
    purpose*: string
    maxInputTokens*: int
    outputReserveTokens*: int
    recipeRef*: RecipeRef
    snapshotRef*: SnapshotRef

  PreparationOmission* = object
    fragmentId*: FragmentId
    reason*: string

  TokenAccountingMode* = enum
    tamMeasured = "measured"
    tamEstimated = "estimated"

  TokenAccounting* = object
    mode*: TokenAccountingMode
    inputTokens*: int
    margin*: int

  PreparationReceipt* = object
    included*: seq[FragmentId]
    omitted*: seq[PreparationOmission]
    tokenAccounting*: TokenAccounting
    budgetScope*: string

  Seed* = object
    schema*: string
    seedId*: SeedId
    fragments*: seq[Fragment]
    binding*: ModelBinding
    receipt*: PreparationReceipt

const
  ModelBindingAllowedFields = [
    "provider", "model", "base_url", "temperature", "max_tokens", "generation"
  ]
  RepoMapEntryRequiredFields = [
    "path", "language", "symbols", "byte_size", "est_tokens", "score"
  ]
  RepoMapEntryAllowedFields = [
    "path", "language", "symbols", "byte_size", "est_tokens", "score"
  ]
  RepoMapRequiredFields = [
    "schema", "root_ref", "budget_tokens", "used_tokens", "truncated", "entries"
  ]
  RepoMapAllowedFields = [
    "schema", "root_ref", "budget_tokens", "used_tokens", "truncated", "entries"
  ]
  FragmentRequiredFields = [
    "fragment_id", "kind", "derivation", "covers_requirements", "required", "est_tokens"
  ]
  FragmentAllowedFields = [
    "fragment_id", "kind", "content_ref", "content", "derivation",
    "covers_requirements", "required", "est_tokens"
  ]
  PrepOrderRequiredFields = [
    "schema", "stage", "purpose", "max_input_tokens", "output_reserve_tokens"
  ]
  PrepOrderAllowedFields = [
    "schema", "stage", "purpose", "max_input_tokens", "output_reserve_tokens",
    "recipe_ref", "snapshot_ref"
  ]
  PreparationOmissionRequiredFields = ["fragment_id", "reason"]
  PreparationOmissionAllowedFields = ["fragment_id", "reason"]
  TokenAccountingRequiredFields = ["mode", "input_tokens", "margin"]
  TokenAccountingAllowedFields = ["mode", "input_tokens", "margin"]
  PreparationReceiptRequiredFields = [
    "included", "omitted", "token_accounting", "budget_scope"
  ]
  PreparationReceiptAllowedFields = [
    "included", "omitted", "token_accounting", "budget_scope"
  ]
  SeedRequiredFields = ["schema", "seed_id", "fragments", "binding", "receipt"]
  SeedAllowedFields = ["schema", "seed_id", "fragments", "binding", "receipt"]

proc parseFragmentKind*(s: string): FragmentKind =
  case s
  of "instruction": fkInstruction
  of "task": fkTask
  of "memory": fkMemory
  of "evidence": fkEvidence
  of "tool_guidance": fkToolGuidance
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown fragment kind: " & s, phase = "context")

proc parseTokenAccountingMode*(s: string): TokenAccountingMode =
  case s
  of "measured": tamMeasured
  of "estimated": tamEstimated
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown token accounting mode: " & s, phase = "context")

proc requireNumberAsFloat(node: JsonNode; field, path: string): float =
  requireField(node, field, {JInt, JFloat}, path)
  if node[field].kind == JInt:
    float(node[field].getBiggestInt())
  else:
    node[field].getFloat()

proc isUnsafeRelativePath(path: string): bool =
  if '\0' in path:
    return true
  let norm = path.replace('\\', '/')
  if norm in ["", "."] or norm.startsWith("/") or norm.endsWith("/") or
     norm.endsWith("/.") or (norm.len >= 2 and norm[1] == ':'):
    return true
  for seg in norm.split('/'):
    if seg == "..":
      return true
  false

# --- ModelBinding ---

proc modelBindingToJson*(b: ModelBinding): JsonNode =
  result = %*{
    "provider": b.provider,
    "model": b.model,
    "base_url": b.baseUrl,
    "temperature": b.temperature,
    "max_tokens": b.maxTokens
  }
  let generation = providerExecutionOptionsToJson(b.generation)
  if generation.len > 0:
    result["generation"] = generation

proc modelBindingFromJson*(node: JsonNode; path = "binding"): ModelBinding =
  requireObject(node, path)
  rejectUnknownKeys(node, ModelBindingAllowedFields, path)
  if node.hasKey("provider"):
    requireField(node, "provider", {JString}, path)
    result.provider = node["provider"].getStr()
  if node.hasKey("model"):
    requireField(node, "model", {JString}, path)
    result.model = node["model"].getStr()
  if node.hasKey("base_url"):
    requireField(node, "base_url", {JString}, path)
    result.baseUrl = node["base_url"].getStr()
  if node.hasKey("temperature"):
    result.temperature = requireNumberAsFloat(node, "temperature", path)
    if result.temperature < 0.0:
      raise newFactoryError(fecValidationFailed,
        path & ".temperature must be >= 0", phase = "context")
  if node.hasKey("max_tokens"):
    result.maxTokens = int(requireIntField(node, "max_tokens", path, minVal = 0))
  if node.hasKey("generation"):
    result.generation = providerExecutionOptionsFromJson(node["generation"], path & ".generation")

# --- RepoMap ---

proc validateRepoMapEntry*(e: RepoMapEntry; path = "repo_map.entries[]") =
  if e.path.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".path must be non-empty", phase = "context")
  if e.path != e.path.strip() or isUnsafeRelativePath(e.path):
    raise newFactoryError(fecValidationFailed,
      path & ".path is invalid or unsafe: " & e.path, phase = "context")
  if e.byteSize < 0:
    raise newFactoryError(fecValidationFailed,
      path & ".byte_size must be >= 0", phase = "context")
  if e.estTokens < 0:
    raise newFactoryError(fecValidationFailed,
      path & ".est_tokens must be >= 0", phase = "context")
  if e.score < 0.0:
    raise newFactoryError(fecValidationFailed,
      path & ".score must be >= 0", phase = "context")

proc validateRepoMap*(m: RepoMap) =
  acceptSchema(m.schema, RepoMapSchema)
  let rootStr = $m.rootRef
  if rootStr.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "repo_map.root_ref must be non-empty", phase = "context")
  if rootStr != rootStr.strip():
    raise newFactoryError(fecValidationFailed,
      "repo_map.root_ref must not have surrounding whitespace", phase = "context")
  if m.budgetTokens <= 0:
    raise newFactoryError(fecValidationFailed,
      "repo_map.budget_tokens must be > 0", phase = "context")
  if m.usedTokens < 0 or m.usedTokens > m.budgetTokens:
    raise newFactoryError(fecValidationFailed,
      "repo_map.used_tokens must be within 0..budget_tokens", phase = "context")
  for idx, entry in m.entries:
    validateRepoMapEntry(entry, "repo_map.entries[" & $idx & "]")

proc repoMapEntryToJson*(e: RepoMapEntry): JsonNode =
  %*{
    "path": e.path,
    "language": e.language,
    "symbols": e.symbols,
    "byte_size": e.byteSize,
    "est_tokens": e.estTokens,
    "score": e.score
  }

proc repoMapEntryFromJson*(node: JsonNode; path = "repo_map.entry"): RepoMapEntry =
  requireObject(node, path)
  rejectUnknownKeys(node, RepoMapEntryAllowedFields, path)
  for req in RepoMapEntryRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.path = requireTrimmedId(node, "path", path)
  requireField(node, "language", {JString}, path)
  result.language = node["language"].getStr()
  result.symbols = requireStringSeqField(node, "symbols", path)
  result.byteSize = requireIntField(node, "byte_size", path, minVal = 0)
  result.estTokens = int(requireIntField(node, "est_tokens", path, minVal = 0))
  result.score = requireNumberAsFloat(node, "score", path)
  validateRepoMapEntry(result, path)

proc repoMapToJson*(m: RepoMap): JsonNode =
  var arr = newJArray()
  for e in m.entries:
    arr.add(repoMapEntryToJson(e))
  %*{
    "schema": (if m.schema.len > 0: m.schema else: RepoMapSchema),
    "root_ref": $m.rootRef,
    "budget_tokens": m.budgetTokens,
    "used_tokens": m.usedTokens,
    "truncated": m.truncated,
    "entries": arr
  }

proc repoMapFromJson*(node: JsonNode; path = "repo_map"): RepoMap =
  requireObject(node, path)
  rejectUnknownKeys(node, RepoMapAllowedFields, path)
  for req in RepoMapRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, RepoMapSchema)
  result.rootRef = snapshotRef(requireTrimmedId(node, "root_ref", path))
  result.budgetTokens = int(requireIntField(node, "budget_tokens", path, minVal = 1))
  result.usedTokens = int(requireIntField(node, "used_tokens", path, minVal = 0))
  result.truncated = requireBoolField(node, "truncated", path)
  requireField(node, "entries", {JArray}, path)
  for idx, item in node["entries"].getElems():
    result.entries.add(repoMapEntryFromJson(item, path & ".entries[" & $idx & "]"))
  validateRepoMap(result)

proc repoMapFromJsonStrict*(raw: string): RepoMap =
  repoMapFromJson(parseJsonStrict(raw))

# --- Fragment ---

proc validateFragment*(f: Fragment; path = "fragment") =
  let fid = $f.fragmentId
  if fid.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".fragment_id must be non-empty", phase = "context")
  if fid != fid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".fragment_id must not have surrounding whitespace", phase = "context")
  let cref = $f.contentRef
  if cref != cref.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".content_ref must not have surrounding whitespace", phase = "context")
  if cref.len == 0 and f.content.len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & " requires content_ref or content", phase = "context")
  if f.derivation.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".derivation must be non-empty", phase = "context")
  if f.estTokens < 0:
    raise newFactoryError(fecValidationFailed,
      path & ".est_tokens must be >= 0", phase = "context")
  for idx, rid in f.coversRequirements:
    let rs = $rid
    if rs.strip().len == 0 or rs != rs.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".covers_requirements[" & $idx & "] must be a trimmed non-empty id",
        phase = "context")

proc fragmentToJson*(f: Fragment): JsonNode =
  var reqs = newJArray()
  for r in f.coversRequirements:
    reqs.add(%($r))
  result = %*{
    "fragment_id": $f.fragmentId,
    "kind": $f.kind,
    "content_ref": $f.contentRef,
    "derivation": f.derivation,
    "covers_requirements": reqs,
    "required": f.required,
    "est_tokens": f.estTokens
  }
  if f.content.len > 0:
    result["content"] = %f.content

proc fragmentFromJson*(node: JsonNode; path = "fragment"): Fragment =
  requireObject(node, path)
  rejectUnknownKeys(node, FragmentAllowedFields, path)
  for req in FragmentRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.fragmentId = fragmentId(requireTrimmedId(node, "fragment_id", path))
  result.kind = parseFragmentKind(requireNonEmptyString(node, "kind", path))
  if node.hasKey("content_ref"):
    requireField(node, "content_ref", {JString}, path)
    result.contentRef = artifactRef(node["content_ref"].getStr())
  if node.hasKey("content"):
    requireField(node, "content", {JString}, path)
    result.content = node["content"].getStr()
  result.derivation = requireNonEmptyString(node, "derivation", path)
  for rid in requireStringSeqField(node, "covers_requirements", path):
    result.coversRequirements.add(requirementId(rid))
  result.required = requireBoolField(node, "required", path)
  result.estTokens = int(requireIntField(node, "est_tokens", path, minVal = 0))
  validateFragment(result, path)

proc fragmentFromJsonStrict*(raw: string): Fragment =
  fragmentFromJson(parseJsonStrict(raw))

# --- PrepOrder ---

proc validatePrepOrder*(p: PrepOrder; path = "prep_order") =
  acceptSchema(p.schema, PrepOrderSchema)
  if p.stage.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".stage must be non-empty", phase = "context")
  if p.purpose.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".purpose must be non-empty", phase = "context")
  if p.maxInputTokens <= 0:
    raise newFactoryError(fecValidationFailed,
      path & ".max_input_tokens must be > 0", phase = "context")
  if p.outputReserveTokens < 0:
    raise newFactoryError(fecValidationFailed,
      path & ".output_reserve_tokens must be >= 0", phase = "context")
  if p.outputReserveTokens >= p.maxInputTokens:
    raise newFactoryError(fecValidationFailed,
      path & ".output_reserve_tokens must be < max_input_tokens", phase = "context")
  let rr = $p.recipeRef
  if rr != rr.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".recipe_ref must not have surrounding whitespace", phase = "context")
  let sr = $p.snapshotRef
  if sr != sr.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".snapshot_ref must not have surrounding whitespace", phase = "context")

proc prepOrderToJson*(p: PrepOrder): JsonNode =
  result = %*{
    "schema": (if p.schema.len > 0: p.schema else: PrepOrderSchema),
    "stage": p.stage,
    "purpose": p.purpose,
    "max_input_tokens": p.maxInputTokens,
    "output_reserve_tokens": p.outputReserveTokens
  }
  if ($p.recipeRef).len > 0:
    result["recipe_ref"] = %($p.recipeRef)
  if ($p.snapshotRef).len > 0:
    result["snapshot_ref"] = %($p.snapshotRef)

proc prepOrderFromJson*(node: JsonNode; path = "prep_order"): PrepOrder =
  requireObject(node, path)
  rejectUnknownKeys(node, PrepOrderAllowedFields, path)
  for req in PrepOrderRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, PrepOrderSchema)
  result.stage = requireNonEmptyString(node, "stage", path)
  result.purpose = requireNonEmptyString(node, "purpose", path)
  result.maxInputTokens = int(requireIntField(node, "max_input_tokens", path, minVal = 1))
  result.outputReserveTokens = int(requireIntField(node, "output_reserve_tokens", path, minVal = 0))
  if node.hasKey("recipe_ref"):
    requireField(node, "recipe_ref", {JString}, path)
    result.recipeRef = recipeRef(node["recipe_ref"].getStr())
  if node.hasKey("snapshot_ref"):
    requireField(node, "snapshot_ref", {JString}, path)
    result.snapshotRef = snapshotRef(node["snapshot_ref"].getStr())
  validatePrepOrder(result, path)

proc prepOrderFromJsonStrict*(raw: string): PrepOrder =
  prepOrderFromJson(parseJsonStrict(raw))

# --- PreparationReceipt ---

proc preparationOmissionToJson*(o: PreparationOmission): JsonNode =
  %*{"fragment_id": $o.fragmentId, "reason": o.reason}

proc preparationOmissionFromJson*(node: JsonNode; path = "omission"): PreparationOmission =
  requireObject(node, path)
  rejectUnknownKeys(node, PreparationOmissionAllowedFields, path)
  for req in PreparationOmissionRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.fragmentId = fragmentId(requireTrimmedId(node, "fragment_id", path))
  result.reason = requireNonEmptyString(node, "reason", path)

proc tokenAccountingToJson*(a: TokenAccounting): JsonNode =
  %*{
    "mode": $a.mode,
    "input_tokens": a.inputTokens,
    "margin": a.margin
  }

proc tokenAccountingFromJson*(node: JsonNode; path = "token_accounting"): TokenAccounting =
  requireObject(node, path)
  rejectUnknownKeys(node, TokenAccountingAllowedFields, path)
  for req in TokenAccountingRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.mode = parseTokenAccountingMode(requireNonEmptyString(node, "mode", path))
  result.inputTokens = int(requireIntField(node, "input_tokens", path, minVal = 0))
  result.margin = int(requireIntField(node, "margin", path, minVal = 0))

proc validatePreparationReceipt*(r: PreparationReceipt; path = "receipt") =
  for idx, fid in r.included:
    let s = $fid
    if s.strip().len == 0 or s != s.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".included[" & $idx & "] must be a trimmed non-empty fragment_id",
        phase = "context")
  for idx, om in r.omitted:
    let s = $om.fragmentId
    if s.strip().len == 0 or s != s.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".omitted[" & $idx & "].fragment_id must be a trimmed non-empty fragment_id",
        phase = "context")
    if om.reason.strip().len == 0:
      raise newFactoryError(fecValidationFailed,
        path & ".omitted[" & $idx & "].reason must be non-empty",
        phase = "context")
  if r.tokenAccounting.inputTokens < 0 or r.tokenAccounting.margin < 0:
    raise newFactoryError(fecValidationFailed,
      path & ".token_accounting counts must be >= 0", phase = "context")
  if r.budgetScope.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".budget_scope must be non-empty", phase = "context")

proc preparationReceiptToJson*(r: PreparationReceipt): JsonNode =
  var incArr = newJArray()
  for fid in r.included:
    incArr.add(%($fid))
  var omArr = newJArray()
  for om in r.omitted:
    omArr.add(preparationOmissionToJson(om))
  %*{
    "included": incArr,
    "omitted": omArr,
    "token_accounting": tokenAccountingToJson(r.tokenAccounting),
    "budget_scope": r.budgetScope
  }

proc preparationReceiptFromJson*(node: JsonNode; path = "receipt"): PreparationReceipt =
  requireObject(node, path)
  rejectUnknownKeys(node, PreparationReceiptAllowedFields, path)
  for req in PreparationReceiptRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  for fid in requireStringSeqField(node, "included", path):
    result.included.add(fragmentId(fid))
  requireField(node, "omitted", {JArray}, path)
  for idx, item in node["omitted"].getElems():
    result.omitted.add(preparationOmissionFromJson(item, path & ".omitted[" & $idx & "]"))
  result.tokenAccounting = tokenAccountingFromJson(
    node["token_accounting"], path & ".token_accounting")
  result.budgetScope = requireNonEmptyString(node, "budget_scope", path)
  validatePreparationReceipt(result, path)

# --- Seed ---

proc validateSeed*(s: Seed; path = "seed") =
  acceptSchema(s.schema, SeedSchema)
  let sid = $s.seedId
  if sid.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".seed_id must be non-empty", phase = "context")
  if sid != sid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".seed_id must not have surrounding whitespace", phase = "context")
  for idx, frag in s.fragments:
    validateFragment(frag, path & ".fragments[" & $idx & "]")
  validatePreparationReceipt(s.receipt, path & ".receipt")

proc seedToJson*(s: Seed): JsonNode =
  var frags = newJArray()
  for f in s.fragments:
    frags.add(fragmentToJson(f))
  %*{
    "schema": (if s.schema.len > 0: s.schema else: SeedSchema),
    "seed_id": $s.seedId,
    "fragments": frags,
    "binding": modelBindingToJson(s.binding),
    "receipt": preparationReceiptToJson(s.receipt)
  }

proc seedFromJson*(node: JsonNode; path = "seed"): Seed =
  requireObject(node, path)
  rejectUnknownKeys(node, SeedAllowedFields, path)
  for req in SeedRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "context")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, SeedSchema)
  result.seedId = seedId(requireTrimmedId(node, "seed_id", path))
  requireField(node, "fragments", {JArray}, path)
  for idx, item in node["fragments"].getElems():
    result.fragments.add(fragmentFromJson(item, path & ".fragments[" & $idx & "]"))
  result.binding = modelBindingFromJson(node["binding"], path & ".binding")
  result.receipt = preparationReceiptFromJson(node["receipt"], path & ".receipt")
  validateSeed(result, path)

proc seedFromJsonStrict*(raw: string): Seed =
  seedFromJson(parseJsonStrict(raw))

proc seedFromPrompt*(prompt: string; binding = ModelBinding();
                     seedIdStr = "seed-prompt";
                     budgetScope = "default"): Seed =
  let est = max(1, (prompt.len + 3) div 4)
  let frag = Fragment(
    fragmentId: fragmentId("frag-prompt"),
    kind: fkTask,
    contentRef: artifactRef(""),
    content: prompt,
    derivation: "exact",
    coversRequirements: @[],
    required: true,
    estTokens: est
  )
  Seed(
    schema: SeedSchema,
    seedId: seedId(seedIdStr),
    fragments: @[frag],
    binding: binding,
    receipt: PreparationReceipt(
      included: @[frag.fragmentId],
      omitted: @[],
      tokenAccounting: TokenAccounting(
        mode: tamEstimated,
        inputTokens: est,
        margin: 0
      ),
      budgetScope: budgetScope
    )
  )

proc seedRenderText*(s: Seed): string =
  var parts: seq[string] = @[]
  for f in s.fragments:
    if f.content.len > 0:
      parts.add(f.content)
    elif ($f.contentRef).len > 0:
      parts.add("[" & $f.kind & ":" & $f.contentRef & "]")
  parts.join("\n\n")
