## Deterministic read-set PreparationCache with negative dependency tracking.
## Pure context module: imports only std/* and nimfactory/contracts/*.

import std/[json, options, os, sets, strutils, tables]
import ../contracts/[context, canonical]

type
  PreparationCacheKey = tuple[cacheKey: string, orderHash: string]

  PreparationCacheEntry* = object
    cacheKey*: string
    orderHash*: string
    seed*: Seed
    readFiles*: Table[string, string]
    negativePaths*: seq[string]

  PreparationCache* = ref object
    entries: Table[PreparationCacheKey, PreparationCacheEntry]
    hits*: int
    misses*: int
    invalidations*: int

proc newPreparationCache*(): PreparationCache =
  PreparationCache(
    entries: initTable[PreparationCacheKey, PreparationCacheEntry](),
    hits: 0,
    misses: 0,
    invalidations: 0
  )

proc clear*(cache: PreparationCache) =
  if cache.isNil:
    return
  cache.entries.clear()

proc len*(cache: PreparationCache): int =
  if cache.isNil:
    return 0
  cache.entries.len

proc orderFingerprint*(order: PrepOrder; binding: ModelBinding): string =
  let payload = %*{
    "order": prepOrderToJson(order),
    "binding": modelBindingToJson(binding)
  }
  sha256Hex(canonicalJson(payload))

proc resolveCachePath(workspaceRoot, p: string): string =
  let clean = p.strip()
  if clean.len == 0:
    return ""
  if isAbsolute(clean): clean
  elif workspaceRoot.len > 0: workspaceRoot / clean
  else: clean

proc pathPresentOnDisk(fullPath: string): bool =
  fullPath.len > 0 and (fileExists(fullPath) or dirExists(fullPath))

proc get*(cache: PreparationCache; workspaceRoot, key, orderHash: string): Option[Seed] =
  ## Return cached Seed iff every recorded read file has identical SHA-256 and
  ## every negative dependency path remains absent on disk.
  if cache.isNil:
    return none(Seed)
  let compound: PreparationCacheKey = (cacheKey: key, orderHash: orderHash)
  if compound notin cache.entries:
    inc cache.misses
    return none(Seed)

  let entry = cache.entries[compound]
  for relPath, expectedHash in entry.readFiles:
    let full = resolveCachePath(workspaceRoot, relPath)
    if full.len == 0 or not fileExists(full):
      cache.entries.del(compound)
      inc cache.invalidations
      return none(Seed)
    var currentHash = ""
    try:
      currentHash = sha256Hex(readFile(full))
    except CatchableError:
      cache.entries.del(compound)
      inc cache.invalidations
      return none(Seed)
    if currentHash != expectedHash:
      cache.entries.del(compound)
      inc cache.invalidations
      return none(Seed)

  for negPath in entry.negativePaths:
    let full = resolveCachePath(workspaceRoot, negPath)
    if pathPresentOnDisk(full):
      cache.entries.del(compound)
      inc cache.invalidations
      return none(Seed)

  inc cache.hits
  some(entry.seed)

proc put*(cache: PreparationCache; workspaceRoot, key, orderHash: string;
          seed: Seed; readPaths: openArray[string];
          negativePaths: openArray[string] = @[]) =
  ## Store Seed alongside SHA-256 digests of all readPaths and absent negativePaths.
  if cache.isNil:
    return
  var files = initTable[string, string]()
  var negList: seq[string] = @[]
  var seenNeg = initHashSet[string]()

  for p in negativePaths:
    let clean = p.strip()
    if clean.len > 0 and clean notin seenNeg:
      seenNeg.incl(clean)
      negList.add(clean)

  for p in readPaths:
    let clean = p.strip()
    if clean.len == 0:
      continue
    let full = resolveCachePath(workspaceRoot, clean)
    if full.len > 0 and fileExists(full):
      files[clean] = sha256Hex(readFile(full))
    elif clean notin seenNeg:
      seenNeg.incl(clean)
      negList.add(clean)

  let compound: PreparationCacheKey = (cacheKey: key, orderHash: orderHash)
  cache.entries[compound] = PreparationCacheEntry(
    cacheKey: key,
    orderHash: orderHash,
    seed: seed,
    readFiles: files,
    negativePaths: negList
  )
