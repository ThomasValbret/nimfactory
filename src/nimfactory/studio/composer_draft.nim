## Pure draft transformations and layout, shared by Nim JS and offline tests.
## Does not qualify, execute or publish recipes.
import std/[json, strutils, tables]

const
  ComposerMaxNodes* = 128
  ComposerMaxCoord* = 40000
  ComposerNodeWidth* = 216
  ComposerNodeHeight* = 114
  ComposerKinds* = ["prep", "coder", "verify", "decision"]

type ComposerPosition* = object
  id*: string
  x*, y*: int

proc composerNodes*(draft: JsonNode): seq[JsonNode] =
  if draft != nil and draft.kind == JObject and draft{"nodes"} != nil and
     draft{"nodes"}.kind == JArray:
    draft{"nodes"}.getElems
  else: @[]

proc composerNode*(draft: JsonNode; id: string): JsonNode =
  for n in composerNodes(draft):
    if n.kind == JObject and n{"id"}.getStr == id: return n

proc visualDraftError*(draft: JsonNode): string =
  if draft == nil or draft.kind != JObject or draft{"nodes"} == nil or draft{"nodes"}.kind != JArray:
    return "nodes must be an array"
  if draft{"nodes"}.len > ComposerMaxNodes: return "visual editor supports at most " & $ComposerMaxNodes & " nodes"
  var seen = initTable[string, bool]()
  for n in composerNodes(draft):
    if n.kind != JObject: return "node must be an object"
    let id = n{"id"}.getStr
    if id.len == 0 or id in seen: return "empty or duplicate id"
    seen[id] = true
    if n{"depends_on"} == nil or n{"depends_on"}.kind != JArray: return "depends_on must be an array"
    for dep in n{"depends_on"}:
      if dep.kind != JString: return "dependency must be a string"
  ""

proc emptyComposerDraft*(objective: string; version: int): JsonNode =
  %*{"schema":"nimfactory.workflow-draft/0.1", "objective":objective,
    "base_plan_version":version, "nodes":[], "composer_layout":{}}

proc composerLayout*(draft: JsonNode): seq[ComposerPosition] =
  ## Longest admitted dependency depth; cycles/missing dependencies remain
  ## visible in an unresolved lane instead of hanging the renderer.
  if visualDraftError(draft).len > 0: return @[]
  let nodes = composerNodes(draft)
  var depth = initTable[string,int]()
  for pass in 0 ..< nodes.len:
    var changed = false
    for n in nodes:
      let id = n{"id"}.getStr
      if id in depth: continue
      var ready = true
      var level = 0
      for dep in n{"depends_on"}:
        if dep.getStr notin depth:
          ready = false
          break
        level = max(level, depth[dep.getStr] + 1)
      if ready:
        depth[id] = level
        changed = true
    if not changed: break
  var lane = 0
  for d in depth.values: lane = max(lane, d+1)
  var rows = initTable[int,int]()
  for n in nodes:
    let id = n{"id"}.getStr
    let col = depth.getOrDefault(id, lane)
    let row = rows.getOrDefault(col, 0)
    rows[col] = row + 1
    let pos = draft{"composer_layout",id}
    var x = 32 + col * 260
    var y = 32 + row * 150
    if pos != nil and pos.kind == JObject and pos{"x"} != nil and pos{"y"} != nil and
       pos{"x"}.kind == JInt and pos{"y"}.kind == JInt:
      x = max(0, min(ComposerMaxCoord, pos{"x"}.getInt))
      y = max(0, min(ComposerMaxCoord, pos{"y"}.getInt))
    result.add(ComposerPosition(id: id, x: x, y: y))

proc ensureLayout(draft: JsonNode) =
  if draft{"composer_layout"} == nil or draft{"composer_layout"}.kind != JObject:
    draft["composer_layout"] = newJObject()

proc addComposerNode*(draft: JsonNode; kind: string): string =
  if visualDraftError(draft).len > 0 or kind notin ComposerKinds or
     composerNodes(draft).len >= ComposerMaxNodes: return ""
  var i = 1
  while composerNode(draft, kind & "-" & $i) != nil: inc i
  result = kind & "-" & $i
  let label = case kind
    of "prep": "Préparer"
    of "coder": "Implémenter"
    of "verify": "Vérifier"
    else: "Décider"
  draft["nodes"].add(%*{"id":result,"kind":kind,"title":label,
    "depends_on":[],"mandate":{"goal":label}})
  ensureLayout(draft)

proc setComposerEdge*(draft: JsonNode; src, dst: string; connected: bool): bool =
  if visualDraftError(draft).len > 0 or src == dst or composerNode(draft,src).isNil: return false
  let target = composerNode(draft,dst)
  if target.isNil: return false
  var deps = newJArray()
  var found = false
  for dep in target["depends_on"]:
    if dep.getStr == src:
      found = true
      if connected: deps.add(dep)
    else: deps.add(dep)
  if connected and not found: deps.add(%src)
  if connected == found: return false
  target["depends_on"] = deps
  ensureLayout(draft)
  true

proc removeComposerNode*(draft: JsonNode; id: string): bool =
  if visualDraftError(draft).len > 0 or composerNode(draft,id).isNil: return false
  var nodes = newJArray()
  for n in composerNodes(draft):
    if n{"id"}.getStr == id: continue
    var deps = newJArray()
    for dep in n["depends_on"]:
      if dep.getStr != id: deps.add(dep)
    n["depends_on"] = deps
    nodes.add(n)
  draft["nodes"] = nodes
  ensureLayout(draft)
  if draft["composer_layout"].hasKey(id): draft["composer_layout"].delete(id)
  true

proc moveComposerNode*(draft: JsonNode; id: string; x,y: int): bool =
  if visualDraftError(draft).len > 0 or composerNode(draft,id).isNil: return false
  ensureLayout(draft)
  draft["composer_layout"][id] = %*{"x":max(0,min(ComposerMaxCoord,x)),
    "y":max(0,min(ComposerMaxCoord,y))}
  true

proc composerNodeConfig*(node: JsonNode): JsonNode =
  result = node.copy()
  for key in ["id","kind","title","depends_on"]:
    if result.hasKey(key): result.delete(key)
  if result{"mandate"} != nil and result{"mandate"}.kind == JObject and
     result["mandate"].hasKey("goal"): result["mandate"].delete("goal")

proc updateComposerNode*(draft: JsonNode; id, title, goal: string; config: JsonNode): bool =
  let n = composerNode(draft,id)
  if n.isNil or config.isNil or config.kind != JObject or title.strip().len == 0 or goal.strip().len == 0: return false
  for key in ["id","kind","title","depends_on"]:
    if config.hasKey(key): return false
  let next = config.copy()
  if next{"mandate"} == nil: next["mandate"] = newJObject()
  if next["mandate"].kind != JObject: return false
  next["mandate"]["goal"] = %goal
  next["id"] = n["id"]
  next["kind"] = n["kind"]
  next["title"] = %title
  next["depends_on"] = n["depends_on"]
  var nodes = newJArray()
  for item in composerNodes(draft):
    nodes.add(if item{"id"}.getStr == id: next else: item)
  draft["nodes"] = nodes
  ensureLayout(draft)
  true
