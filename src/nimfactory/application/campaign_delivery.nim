## Additional evidence for an opt-in campaign against a disposable Git destination.
## The product command service remains the only writer of the delivered commit.
import std/[os, strutils, json, tables, sets]
import nimfactory/project/[local_delivery, pipeline, tree_id]
import nimfactory/contracts/canonical

proc git(root: string; args: openArray[string]): string =
  let r = gitCapture(root, args)
  if r.exitCode != 0:
    raise newException(ValueError, "campaign Git observation failed: " & args[0])
  r.output.strip(leading = false, chars = {'\r', '\n'})

proc commitCampaignSeed*(root: string) =
  if dirExists(root / ".git") or fileExists(root / ".git") or symlinkExists(root / ".git"):
    raise newException(ValueError, "campaign requires a fresh destination")
  discard git(root, ["init", "-q", "--template=", "-b", "nf/delivery"])
  discard git(root, ["config", "user.name", "NimFactory campaign"])
  discard git(root, ["config", "user.email", "campaign@example.invalid"])
  discard git(root, ["config", "core.hooksPath", "/dev/null"])
  discard git(root, ["add", "-f", "-A", "--", "."])
  discard git(root, ["commit", "--allow-empty", "-qm", "Frozen campaign seed"])

proc gitEvidence*(root: string): JsonNode =
  if not dirExists(root / ".git") or symlinkExists(root / ".git") or
      git(root, ["rev-parse", "--show-toplevel"]) != root:
    raise newException(ValueError, "campaign Git destination changed")
  discard git(root, ["diff", "--cached", "--quiet", "HEAD", "--"])
  result = %*{"head": git(root, ["rev-parse", "HEAD"]),
    "branch": git(root, ["symbolic-ref", "--short", "HEAD"]),
    "status": git(root, ["status", "--porcelain=v1", "--untracked-files=all", "-z"]),
    "tree_hash": treeFingerprint(root)}

proc fileMap(files: JsonNode): Table[string, JsonNode] =
  for f in files: result[f["path"].getStr] = f

proc attestDestination*(row, files: JsonNode; outcome: ProjectReport): bool =
  let root = row["case_root"].getStr / "cwd"
  let proof = deliveryProjection(outcome.doc)
  let current = gitEvidence(root)
  let before = row["initial_git"]
  let delivery = loadDeliveryState(outcome.doc)
  row["destination"] = current
  row["destination_files"] = files
  if outcome.verdict != "delivered_local" or not proof{"destination_verified"}.getBool or
      not proof{"materialized_local"}.getBool or proof{"destination_tree"}.getStr != root or
      proof{"destination_hash"} != current["tree_hash"] or
      current["head"].getStr != delivery.deliveredCommit or
      current["branch"].getStr != delivery.deliveredBranch or
      current["branch"] != before["branch"] or current["status"] != before["status"] or
      git(root, ["rev-parse", "HEAD^"]) != before["head"].getStr:
    return false
  let changes = git(root, ["diff", "--no-renames", "--name-only", "-z", "HEAD^", "HEAD", "--"])
  let paths = changes.split('\0').toHashSet
  let actual = fileMap(files)
  for edit in row["protected_files"]:
    let path = edit["path"].getStr
    if path in paths or actual.getOrDefault(path) != edit: return false
  row["managed_diff"] = delivery.userProtections{"managed_delta"}
  row["diff_origin"] = %"project_delivery_commit"
  true
