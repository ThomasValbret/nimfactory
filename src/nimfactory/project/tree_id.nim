## Served-tree identity — SHA-256 content manifest of the directory actually opened.
## Must match snapshotAcceptedTree hashing (pipeline) so preview can
## recompute and compare without trusting a launcher TREE_SHA string.

import std/[os, strutils, algorithm, json]
import ../artifacts/sha256
import ../contracts/ids

const SkipTreeNames* = ["nimcache", "build", ".git", "inject", ".nimfactory", "__pycache__"]

proc pathSkipped*(relOrAbs: string): bool =
  ## Match snapshot copyTree exclusions (SkipTreeNames at any path segment).
  let norm = relOrAbs.replace('\\', '/')
  for part in norm.split('/'):
    if part in SkipTreeNames:
      return true
  false

proc collectTreeFiles(root: string): seq[tuple[rel, absPath: string]] =
  if root.len == 0 or not dirExists(root):
    return @[]
  for path in walkDirRec(root):
    let rel = relativePath(path, root).replace('\\', '/')
    if fileExists(path) and not pathSkipped(rel):
      result.add((rel, path))
  result.sort(proc (a, b: tuple[rel, absPath: string]): int = cmp(a.rel, b.rel))

proc treeFingerprint*(root: string): string =
  ## Canonical SHA-256 content manifest hash of relative paths + contents under `root`.
  ## Aligns with accepted-tree snapshot (pipeline.copyTree skip set).
  if root.len == 0 or not dirExists(root):
    return ""
  let entries = collectTreeFiles(root)
  var manifest = "nimfactory.tree-manifest/0.2\n"
  for item in entries:
    let data = readFile(item.absPath)
    manifest.add(item.rel)
    manifest.add('\t')
    manifest.add($data.len)
    manifest.add('\t')
    manifest.add(sha256Hex(data))
    manifest.add('\n')
  sha256Hex(manifest)

proc treeIdForDir*(root: string): TreeId =
  let fp = treeFingerprint(root)
  if fp.len == 0:
    return treeId("")
  treeId("tree-sha256-" & fp)

proc servedTreeManifest*(root: string): JsonNode =
  ## File list + recomputed SHA-256 manifest for Studio / oracle comparison.
  result = newJObject()
  result["root"] = %absolutePath(root)
  let entries = collectTreeFiles(root)
  var files = newJArray()
  var fileHashes = newJObject()
  var manifest = "nimfactory.tree-manifest/0.2\n"
  for item in entries:
    let data = readFile(item.absPath)
    let fHash = sha256Hex(data)
    files.add(%item.rel)
    fileHashes[item.rel] = %fHash
    manifest.add(item.rel)
    manifest.add('\t')
    manifest.add($data.len)
    manifest.add('\t')
    manifest.add(fHash)
    manifest.add('\n')
  let fp = if dirExists(root): sha256Hex(manifest) else: ""
  let tid = if fp.len == 0: "" else: "tree-sha256-" & fp
  result["alg"] = %"sha256"
  result["hash"] = %fp
  result["tree_id"] = %tid
  result["files"] = files
  result["file_count"] = %entries.len
  result["file_hashes"] = fileHashes
