## Project-scoped durable budget ledger helpers (M11 étape 4).
##
## Composition opens one FileBudgetLedger per project under
## `{storeDir}/budgets/{projectId}.ledger`. CLI and Studio workers share the
## same on-disk authority via openFileBudgetLedger's in-process registry.

import std/[json, os, strutils]
import ./file_ledger
import ./types

const
  DefaultProjectCeilingMicroUsd* = "10000000"
  DefaultProjectMaxSends* = 200

proc projectScope*(projectId: string; series = 0): string =
  ## The optional index is assigned by the campaign host, never from a model.
  result = "default"
  if series > 0: result.add("/series-" & $series)
  if projectId.strip().len > 0: result.add("/" & projectId.strip())

proc sanitizeProjectId*(projectId: string): string =
  result = projectId.strip()
  if result.len == 0:
    result = "default"
  for i in 0 ..< result.len:
    let c = result[i]
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.'}:
      result[i] = '_'

proc projectBudgetPath*(storePath, projectId: string): string =
  ## Durable ledger path next to the project SQLite store.
  let parent =
    if storePath.len == 0: getTempDir() / "nimfactory_budgets"
    else: splitPath(absolutePath(storePath)).head
  parent / "budgets" / sanitizeProjectId(projectId)

proc defineNestedBudgetScopes(l: FileBudgetLedger; leafScope, ceilingMicroUsd: string;
                               maxSends: int) =
  for sp in scopeChain(leafScope):
    # Reopening a ledger is not permission to increase an existing envelope.
    l.defineScope(sp, ceilingMicroUsd, maxSends, onlyIfMissing = true)

proc openProjectBudgetLedger*(
    storePath, projectId: string;
    ceilingMicroUsd = DefaultProjectCeilingMicroUsd;
    maxSends = DefaultProjectMaxSends
): FileBudgetLedger =
  ## Open (or reopen) the durable project ledger and ensure nested default scope.
  let leaf = "default/" & sanitizeProjectId(projectId)
  result = openFileBudgetLedger(projectBudgetPath(storePath, projectId))
  try:
    defineNestedBudgetScopes(result, leaf, ceilingMicroUsd, maxSends)
  except CatchableError:
    closeFileBudgetLedger(result)
    raise

proc ensureBudgetLeaf*(
    l: FileBudgetLedger; leafScope: string;
    ceilingMicroUsd = DefaultProjectCeilingMicroUsd;
    maxSends = DefaultProjectMaxSends
) =
  ## Define missing prefixes for a step/specialist leaf under an open ledger.
  if l.isNil or leafScope.strip().len == 0:
    return
  for sp in scopeChain(leafScope.strip()):
    l.defineScope(sp, ceilingMicroUsd, maxSends, onlyIfMissing = true)

proc budgetProjection*(l: FileBudgetLedger; leafScope: string): JsonNode =
  ## Remaining / reserved / spent / unknown / blocked projection for CLI + Studio.
  result = %*{
    "schema": "nimfactory.budget-projection/0.1",
    "scope": leafScope,
    "remaining_microusd": "0",
    "reserved_microusd": "0",
    "spent_microusd": "0",
    "ceiling_microusd": "0",
    "sends_remaining": 0,
    "sends_reserved": 0,
    "sends_spent": 0,
    "max_sends": 0,
    "unknown_reservations": 0,
    "blocked": false,
    "ledger_present": false
  }
  if l.isNil:
    return
  result["ledger_present"] = %true
  let snap = l.snapshot()
  var matched: JsonNode = nil
  let want = leafScope.strip()
  for s in snap{"scopes"}:
    if s{"scope"}.getStr == want:
      matched = s
      break
  if matched.isNil and snap{"scopes"}.len > 0:
    ## Fall back to longest matching prefix.
    var bestLen = -1
    for s in snap{"scopes"}:
      let sp = s{"scope"}.getStr
      if want == sp or want.startsWith(sp & "/"):
        if sp.len > bestLen:
          bestLen = sp.len
          matched = s
  if matched.isNil:
    return
  let ceiling = matched{"ceiling_microusd"}.getStr("0")
  let reserved = matched{"reserved_microusd"}.getStr("0")
  let spent = matched{"spent_microusd"}.getStr("0")
  let maxSends = matched{"max_sends"}.getInt(0)
  let sendsReserved = matched{"sends_reserved"}.getInt(0)
  let sendsSpent = matched{"sends_spent"}.getInt(0)
  var remaining = parseBigIntStr(ceiling) - parseBigIntStr(reserved) -
                  parseBigIntStr(spent)
  if remaining < 0: remaining = 0
  var sendsRem = maxSends - sendsReserved - sendsSpent
  if sendsRem < 0: sendsRem = 0
  var unknownCount = 0
  for reservation in snap{"reservations"}.getElems:
    let scope = reservation{"scope_path"}.getStr
    if reservation{"state"}.getStr == "unknown" and
        (scope == want or scope.startsWith(want & "/")):
      inc unknownCount
  let blocked =
    (maxSends > 0 and sendsRem <= 0) or remaining <= 0
  result["ceiling_microusd"] = %ceiling
  result["reserved_microusd"] = %reserved
  result["spent_microusd"] = %spent
  result["remaining_microusd"] = %($remaining)
  result["max_sends"] = %maxSends
  result["sends_reserved"] = %sendsReserved
  result["sends_spent"] = %sendsSpent
  result["sends_remaining"] = %sendsRem
  result["unknown_reservations"] = %unknownCount
  result["blocked"] = %blocked
  result["ledger_dir"] = snap{"ledger_dir"}
