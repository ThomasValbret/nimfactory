## Pure-projection Studio SPA client compiled to /studio.js (`nim js`).
## Renders engine-supplied snapshots and dispatches commands; never synthesizes verdicts.
## Command envelopes use the same codec as the service (nimfactory.command-envelope/0.2).

import std/[dom, json, strutils, sequtils]
import ./ide_lex
import ./composer_draft

const
  StudioSchema* = "nimfactory.studio/v1"
  CommandSchema* = "nimfactory.command-envelope/0.2"
  PendingKey = "nf.studio.pending.v1"
  CmdStorageKey = "nf.studio.activeCommand"
  CmdProjectStorageKey = "nf.studio.activeCommandProject"

type
  Pending = ref object
    cid, pid, kind, message: string
    uncertain, polling: bool
  ViewMode = enum workflows = "Workflows", newwf = "Nouveau", plan = "Plan", composer = "Compositeur", ide = "IDE", code = "Code", providers = "Fournisseurs"
  CodeTab = enum diff = "Diff", source = "Source", receipt = "Reçu"

var
  model = newJObject()
  projectsModel = newJObject()
  providerView = newJObject()
  providerFilter = ""
  providerState = "idle"
  activeProjectId = ""
  lastReceipt = newJObject()
  selection = ""
  view = workflows
  tab = diff
  sourceCacheKey = ""
  sourceBody = ""
  sourceState = "idle"
  pending: seq[Pending] = @[]
  storageError = ""
  objectiveDraft = ""
  refinementDraft = ""
  framingAnswerDraft = ""
  oraclePathDraft = ""
  workflowDraftText = ""
  editPathDraft = ""
  editContentDraft = ""
  newProjIdDraft = ""
  newProjObjDraft = ""
  reassignRoleDraft = "implementer"
  reassignOwnerDraft = "worker-1"
  note = ""
  offline = false
  showAllEvents = false
  highlight = ""
  refreshGen = 0
  refreshing = false
  listing = false
  sourceGen = 0
  skipDraftCapture = false
  draftRevision = -1
  draftPlanVersion = -1
  draftHash = ""
  editBaseHash = ""
  editBaseRef = ""
  editPlanVersion = -1
  ideZone = "source"
  ideFilesModel = newJObject()
  ideFile = newJObject()
  ideText = ""
  ideFilter = ""
  ideState = "idle"
  idePanel = "diagnostics"
  ideGen = 0
  ideListKey = ""
  ideSaving = false
  ideTabs: seq[string] = @[]
  ideSearchQuery = ""
  ideSearchModel = newJObject()
  ideSearchGen = 0
  ideSearchState = ""
  studioTheme = "moss"
  composerSelected = ""
  composerFrom = ""
  composerExpert = false
  composerBaseline = ""
  composerFormBase = ""
  composerTitle = ""
  composerGoal = ""
  composerConfig = ""
  composerNotice = ""

type HttpRead {.importc.} = ref object
  status*: int
  readyState*: int
  timeout*: int
  responseText*: cstring
  onreadystatechange*: proc()

proc newGet(): HttpRead {.importjs: "new XMLHttpRequest()".}
proc open(req: HttpRead; meth, url: cstring) {.importjs: "#.open(#,#,true)".}
proc send(req: HttpRead) {.importjs: "#.send()".}
proc sendBody(req: HttpRead; body: cstring) {.importjs: "#.send(#)".}
proc setRequestHeader(req: HttpRead; key, value: cstring) {.importjs: "#.setRequestHeader(#,#)".}
proc uriPart(text: cstring): cstring {.importjs: "encodeURIComponent(#)".}
proc actionTarget(node: Node): Element {.importjs: "#.closest?.('[data-action]')".}
proc activeId(): cstring {.importjs: "(document.activeElement?.id || '')".}
proc wireIdeEditor(update: proc()) {.importjs: """((update) => {const e=document.getElementById("ide-content"),g=document.querySelector(".ide-gutter"),h=document.getElementById("ide-highlight");if(!e||!g||!h)return;const scroll=()=>{g.scrollTop=e.scrollTop;h.scrollTop=e.scrollTop;h.scrollLeft=e.scrollLeft;};const sync=()=>{g.textContent=Array.from({length:Math.min(5000,e.value.split("\n").length)},(_,i)=>i+1).join("\n")+"\n";update();scroll();};e.addEventListener("scroll",scroll);e.addEventListener("input",sync);e.addEventListener("keydown",ev=>{if(ev.key==="Tab"&&!e.readOnly&&!ev.shiftKey){ev.preventDefault();e.setRangeText("  ",e.selectionStart,e.selectionEnd,"end");sync();}if((ev.ctrlKey||ev.metaKey)&&ev.key.toLowerCase()==="s"){ev.preventDefault();document.querySelector("[data-action='ide_save']")?.click();}});scroll();})(#)""".}
proc applyTheme(theme: cstring) {.importjs: """((t)=>{document.documentElement.dataset.theme=t;const s=document.getElementById("theme-picker");if(s)s.value=t;try{localStorage.setItem("nf.studio.theme",t)}catch(_){}})(#)""".}
proc storedTheme(): cstring {.importjs: """(()=>{try{return localStorage.getItem("nf.studio.theme")||"moss"}catch(_){return "moss"}})()""".}
proc jumpToLine(line: int) {.importjs: """((n)=>{const e=document.getElementById("ide-content");if(!e)return;let p=0;for(let i=1;i<n;i++){const j=e.value.indexOf("\n",p);if(j<0)break;p=j+1;}e.focus();e.setSelectionRange(p,p);e.scrollTop=Math.max(0,(n-3)*parseFloat(getComputedStyle(e).lineHeight));e.dispatchEvent(new Event("scroll"));})(#)""".}
proc composerScroll(pid: cstring; horizontal: bool): int {.importjs: """((pid,h)=>{const s=document.querySelector(".composer-shell");const p=s?.querySelector(".composer-scroll");return s?.dataset.project===pid&&p?Math.round(h?p.scrollLeft:p.scrollTop):0})(#,#)""".}
proc restoreComposerScroll(x,y: int) {.importjs: """((x,y)=>{const p=document.querySelector(".composer-scroll");if(p){p.scrollLeft=x;p.scrollTop=y;}})(#,#)""".}
proc composerDragging(): bool {.importjs: "Boolean(document.querySelector('.composer-canvas[data-dragging]'))".}
proc wireComposerDrag(done: proc(id: cstring; x,y: int)) {.importjs: """((done)=>{const canvas=document.querySelector(".composer-canvas");if(!canvas)return;for(const grip of canvas.querySelectorAll(".composer-grip")){grip.addEventListener("pointerdown",e=>{if(e.button!==0||grip.disabled)return;const node=grip.closest(".composer-node");const x=node.offsetLeft,y=node.offsetTop,sx=e.clientX,sy=e.clientY;let nx=x,ny=y;canvas.dataset.dragging="1";grip.setPointerCapture(e.pointerId);const move=ev=>{nx=Math.max(0,Math.min(40000,Math.round(x+ev.clientX-sx)));ny=Math.max(0,Math.min(40000,Math.round(y+ev.clientY-sy)));node.style.left=nx+"px";node.style.top=ny+"px";};const stop=ev=>{grip.removeEventListener("pointermove",move);grip.removeEventListener("pointerup",stop);grip.removeEventListener("pointercancel",cancel);delete canvas.dataset.dragging;if(nx!==x||ny!==y)done(node.dataset.node,nx,ny);};const cancel=()=>{nx=x;ny=y;node.style.left=x+"px";node.style.top=y+"px";stop();};grip.addEventListener("pointermove",move);grip.addEventListener("pointerup",stop);grip.addEventListener("pointercancel",cancel);});}})(#)""".}
proc fieldValue(id: cstring): cstring {.importjs: "(document.getElementById(#)?.value || '')".}
proc mintCommandId(prefix: cstring): cstring {.importjs: "(# + '-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10))".}
proc sessionGet(key: cstring): cstring {.importjs: "((k)=>{try{return sessionStorage.getItem(k)||''}catch(_){return ''}})(#)".}
proc sessionSet(key, value: cstring): bool {.importjs: "((k,v)=>{try{sessionStorage.setItem(k,v);return sessionStorage.getItem(k)===v}catch(_){return false}})(#,#)".}
proc sessionDel(key: cstring) {.importjs: "((k)=>{try{sessionStorage.removeItem(k)}catch(_){}})(#)".}
proc confirmAction(message: cstring): bool {.importjs: "window.confirm(#)".}
proc bodyOrEmpty(text: cstring): string =
  if text.isNil: "" else: $text

proc receiptBody(text: cstring): JsonNode =
  # JS JSON.parse throws a native SyntaxError, including for aborted XHR.
  let raw = bodyOrEmpty(text)
  if raw.len == 0: return nil
  try: result = parseJson(raw)
  except: result = nil

proc safeElems(node: JsonNode): seq[JsonNode] =
  ## Absent / null snapshot fields must not crash the SPA.
  if node.isNil or node.kind != JArray: @[] else: node.getElems

proc isPlainObject(node: JsonNode): bool =
  ## Optional object fields (plan_delta, active_step, …) may be null/absent.
  not node.isNil and node.kind == JObject

proc isIntervention(kind: string): bool =
  kind in ["pause", "abort", "confirm_response", "approve_step", "reject_step"]

proc pendingFor(pid: string; intervention: bool): bool =
  for item in pending:
    if item.pid == pid and item.kind.isIntervention == intervention: return true

template busy: bool = pendingFor(activeProjectId, false)
template controlBusy: bool = pendingFor(activeProjectId, true)

proc persistActiveCommand(): bool =
  # One atomic storage entry across projects. Never store payloads, code or prompts.
  var items = newJArray()
  for item in pending:
    items.add(%*{"command_id":item.cid, "project_id":item.pid, "command":item.kind})
  result = sessionSet(PendingKey, cstring($items))
  if result:
    sessionDel(CmdStorageKey)
    sessionDel(CmdProjectStorageKey)

proc restoreActiveCommand() =
  let raw = $sessionGet(PendingKey)
  if raw.len > 0:
    try:
      let items = parseJson(raw)
      for entry in safeElems(items):
        let cid = entry{"command_id"}.getStr
        let pid = entry{"project_id"}.getStr
        if cid.len > 0 and pid.len > 0:
          pending.add(Pending(cid:cid, pid:pid, kind:entry{"command"}.getStr))
    except:
      storageError = "Suivi de commande illisible. Vérifiez le journal avant de relancer."
  else:
    let cid = $sessionGet(CmdStorageKey)
    let pid = $sessionGet(CmdProjectStorageKey)
    if cid.len > 0 and pid.len > 0: pending.add(Pending(cid:cid, pid:pid))
  if pending.len > 0: activeProjectId = pending[^1].pid

proc setConnection(online: bool; text: string) =
  offline = not online
  let sig = document.querySelector(".signal")
  if sig != nil:
    sig.className = if online: "signal on" else: "signal off"
  let conn = document.getElementById("connection")
  if conn != nil: conn.textContent = cstring(text)

proc html(s: string): string =
  escapeCode(s)

proc put(id, content: string) =
  let el = document.getElementById(id)
  if el != nil: el.innerHTML = cstring(content)

proc button(action, label, cls: string; active = false; disabled = false;
            extraAttrs = ""): string =
  let a = if active: " active" else: ""
  let d = if disabled: " disabled" else: ""
  let ex = (if extraAttrs.len > 0: " " & extraAttrs else: "") &
    " aria-pressed=\"" & (if active: "true" else: "false") & "\""
  "<button type='button' class='" & cls & a & "' data-action='" & action & "'" & ex & d & ">" &
    html(label) & "</button>"

proc currentProjectId(): string =
  if activeProjectId.len > 0: return activeProjectId
  model{"project_id"}.getStr

proc graphNodes(): seq[JsonNode] =
  ## Server owns recipe_nodes←steps merge (M11 §5.1.1). Prefer merged nodes;
  ## fall back to steps when topology is absent. Never prefer stale pending
  ## recipe_nodes over steps that already carry accepted_tree / change.
  let rn = safeElems(model{"recipe_nodes"})
  let steps = safeElems(model{"steps"})
  if rn.len == 0: return steps
  var rnHasExec = false
  for n in rn:
    if n{"accepted_tree_hash"}.getStr.len > 0 or n{"change"} != nil or
       n{"controls_executed"} != nil or
       (n{"status"}.getStr.len > 0 and n{"status"}.getStr != "pending"):
      rnHasExec = true
      break
  if rnHasExec or steps.len == 0: return rn
  steps

proc selected(): JsonNode =
  for step in graphNodes():
    if step{"id"}.getStr == selection: return step
  newJNull()

proc detailLine(label, value: string): string =
  if value.len == 0: "" else: "<div><span class='kicker'>" & html(label) & "</span>" &
    "<span>" & html(value) & "</span></div>"

proc verdictLabel(state: string): string =
  case state
  of "blocked": "bloqué"
  of "interrupted": "interrompu"
  of "pause_requested": "pause demandée"
  of "paused": "en pause"
  of "aborted": "abandonné"
  of "failed", "verify_failed": "échec vérification"
  of "running": "en cours"
  of "pending": "en attente"
  of "done": "terminé (prouvé)"
  else:
    if state.len > 0: state else: "prêt"

proc controlResultLabel(st: string): string =
  if st == "passed": "réussi"
  elif st == "failed": "échoué"
  elif st == "timeout": "expiré"
  elif st == "error": "erreur"
  elif st.len > 0: st
  else: "non exécuté"

proc hasCmd(name: string): bool =
  for c in safeElems(model{"capabilities","commands"}):
    if c.getStr == name: return true
  false

proc stepDiff(step: JsonNode): string =
  if step.isNil or step.kind != JObject: return ""
  let d = step{"diff"}.getStr
  if d.len > 0: return d
  step{"readable_diff"}.getStr

proc hasTab(step: JsonNode; which: CodeTab): bool =
  if step.isNil or step.kind != JObject: return false
  case which
  of diff: stepDiff(step).len > 0
  of source: step{"accepted_tree_hash"}.getStr.len > 0 and
    step{"change","target_file"}.getStr.len > 0
  of receipt: step{"verify"} != nil

proc hasIde(step: JsonNode): bool = step.hasTab(diff) or step.hasTab(source) or step.hasTab(receipt)

proc captureDraft() =
  if skipDraftCapture: return
  if document.getElementById("ide-content") != nil:
    ideText = $fieldValue("ide-content")
  if document.getElementById("ide-filter") != nil:
    ideFilter = $fieldValue("ide-filter")
  if document.getElementById("ide-search") != nil:
    ideSearchQuery = $fieldValue("ide-search")
  if document.getElementById("ask-objective") != nil:
    objectiveDraft = $fieldValue("ask-objective")
  if document.getElementById("revise-input") != nil:
    refinementDraft = $fieldValue("revise-input")
  if document.getElementById("framing-answer") != nil:
    framingAnswerDraft = $fieldValue("framing-answer")
  if document.getElementById("oracle-path") != nil:
    oraclePathDraft = $fieldValue("oracle-path")
  if document.getElementById("workflow-draft") != nil:
    workflowDraftText = $fieldValue("workflow-draft")
  if document.getElementById("composer-title") != nil:
    composerTitle = $fieldValue("composer-title")
    composerGoal = $fieldValue("composer-goal")
    composerConfig = $fieldValue("composer-config")
  if document.getElementById("edit-path") != nil:
    editPathDraft = $fieldValue("edit-path")
  if document.getElementById("edit-content") != nil:
    editContentDraft = $fieldValue("edit-content")
  if document.getElementById("new-proj-id") != nil:
    newProjIdDraft = $fieldValue("new-proj-id")
  if document.getElementById("new-proj-obj") != nil:
    newProjObjDraft = $fieldValue("new-proj-obj")
  if document.getElementById("reassign-role") != nil:
    reassignRoleDraft = $fieldValue("reassign-role")
  if document.getElementById("reassign-owner") != nil:
    reassignOwnerDraft = $fieldValue("reassign-owner")

proc resetSource() =
  inc sourceGen
  sourceCacheKey = ""
  sourceBody = ""
  sourceState = "idle"

proc editorText(body: string): string = body.replace("\r\n", "\n").replace("\r", "\n")

proc ideDirty(): bool =
  ideFile{"path"}.getStr.len > 0 and ideText != editorText(ideFile{"text"}.getStr)

proc ideSavedText(): string =
  let original = ideFile{"text"}.getStr
  if "\r\n" in original and "\n" notin original.replace("\r\n", "") and "\r" notin original.replace("\r\n", ""):
    return ideText.replace("\n", "\r\n")
  ideText

proc resetIde() =
  inc ideGen
  ideFilesModel = newJObject()
  ideFile = newJObject()
  ideText = ""
  ideFilter = ""
  ideState = "idle"
  ideListKey = ""
  ideSaving = false
  ideTabs = @[]
  inc ideSearchGen
  ideSearchQuery = ""
  ideSearchModel = newJObject()
  ideSearchState = ""
  skipDraftCapture = true

proc resetComposer() =
  composerSelected = ""
  composerFrom = ""
  composerExpert = false
  composerBaseline = ""
  composerFormBase = ""
  composerTitle = ""
  composerGoal = ""
  composerConfig = ""
  composerNotice = ""

proc composerFormValue(): string =
  $(%*[composerTitle, composerGoal, composerConfig])

proc composerFormDirty(): bool =
  composerFormBase.len > 0 and composerFormBase != composerFormValue()

proc composerDirty(): bool =
  if composerFormDirty(): return true
  if workflowDraftText.strip().len == 0 and composerBaseline.len == 0: return false
  try:
    return parseJson(workflowDraftText) != parseJson(composerBaseline)
  except CatchableError: return workflowDraftText != composerBaseline

proc currentComposerDraft(): JsonNode =
  try: parseJson(workflowDraftText)
  except CatchableError: nil

proc selectComposerNode(draft: JsonNode; id: string) =
  let n = composerNode(draft,id)
  composerSelected = if n.isNil: "" else: id
  if n.isNil:
    composerFormBase = ""
    composerTitle = ""
    composerGoal = ""
    composerConfig = ""
  else:
    composerTitle = n{"title"}.getStr
    composerGoal = n{"mandate","goal"}.getStr
    composerConfig = composerNodeConfig(n).pretty()
    composerFormBase = composerFormValue()

proc initComposerDraft() =
  if draftRevision >= 0 or model{"project_id"}.getStr.len == 0 or
     model{"project_id"}.getStr != currentProjectId(): return
  let stored = model{"workflow_draft"}
  draftRevision = stored{"draft_revision"}.getInt
  draftPlanVersion = model{"current_plan_version"}.getInt
  draftHash = stored{"draft_hash"}.getStr
  if stored != nil and stored.kind == JObject:
    draftPlanVersion = stored{"base_plan_version"}.getInt(draftPlanVersion)
    workflowDraftText = $stored
  else:
    workflowDraftText = $emptyComposerDraft(model{"objective"}.getStr("Workflow"), draftPlanVersion)
  composerBaseline = workflowDraftText
  selectComposerNode(currentComposerDraft(), "")

proc resetProjectContext(pid: string) =
  resetComposer()
  resetIde()
  ideZone = "source"
  # Never capture the old DOM after switching identity. Clear local drafts,
  # receipt and selection before enabling any command on the new project.
  inc refreshGen
  refreshing = false
  activeProjectId = pid
  model = newJObject()
  lastReceipt = newJObject()
  selection = ""
  highlight = ""
  note = ""
  objectiveDraft = ""
  refinementDraft = ""
  framingAnswerDraft = ""
  oraclePathDraft = ""
  workflowDraftText = ""
  draftRevision = -1
  draftPlanVersion = -1
  draftHash = ""
  editPathDraft = ""
  editContentDraft = ""
  editBaseRef = ""
  editBaseHash = ""
  editPlanVersion = -1
  reassignRoleDraft = "implementer"
  reassignOwnerDraft = "worker-1"
  resetSource()
  skipDraftCapture = true

proc deltaList(items: JsonNode; emptyLabel: string): string =
  let elems = items.getElems
  if elems.len == 0: return "<p class='fine'>" & html(emptyLabel) & "</p>"
  var rows = "<ul class='delta'>"
  for item in elems:
    rows.add("<li><code>" & html(item{"id"}.getStr) & "</code> " &
      html(item{"title"}.getStr) & " <span>" & html(item{"reason"}.getStr) & "</span></li>")
  rows & "</ul>"

proc proofList(items: JsonNode; emptyLabel: string): string =
  let elems = items.getElems
  if elems.len == 0: return "<p class='fine'>" & html(emptyLabel) & "</p>"
  var rows = "<ul class='proofs'>"
  for item in elems:
    rows.add("<li><strong>" & html(item{"id"}.getStr) & "</strong> " &
      html(item{"title"}.getStr) & " <code>" & html(item{"file"}.getStr) & "</code></li>")
  rows & "</ul>"

proc commandWatch(): string =
  if storageError.len > 0:
    result.add("<p role='alert' class='verdict-alert'>" & html(storageError) & "</p>")
  for item in pending:
    if item.pid != currentProjectId(): continue
    let label = if item.message.len > 0: item.message else: "Vérification du reçu…"
    result.add("<section class='command-watch' data-pending-command='" & html(item.cid) &
      "' role='status'><b>" & html(item.kind) & "</b><span>" & html(label) &
      "</span><code>" & html(item.cid) & "</code>")
    if item.uncertain:
      result.add(button("detach_command", "Arrêter le suivi", "ghost",
        extraAttrs = "data-command-id='" & html(item.cid) & "'"))
    result.add("</section>")

proc countText(value: JsonNode): string =
  if value == nil or value.kind != JInt: "inconnu" else: $value.getBiggestInt

proc usageText(usage: JsonNode): string =
  let cost = usage{"cost_microusd"}.getStr
  let price = if cost.len == 0 or cost == "unknown": "coût inconnu"
              else: cost & " µUSD" & (case usage{"accounting_kind"}.getStr
                of "estimated": " estimés"
                of "reported": " déclarés"
                else: "")
  countText(usage{"total_tokens"}) & " tok · " & price

proc receiptPanel(): string =
  if lastReceipt.isNil or lastReceipt.kind != JObject or lastReceipt.len == 0: return ""
  let ok = lastReceipt{"ok"}.getBool
  let replayed = lastReceipt{"replayed"}.getBool
  let cls = if ok: "receipt ok" else: "receipt bad"
  result = "<section class='" & cls & "'>"
  result.add("<div class='receipt-head'><span class='kicker'>REÇU COMMANDE</span><strong>" &
    html(lastReceipt{"command"}.getStr) & " — " & html(lastReceipt{"verdict"}.getStr) &
    "</strong>")
  if replayed:
    result.add("<span class='pill muted'>rejoué (0 nouvel appel)</span>")
  result.add("</div><p>" & html(lastReceipt{"message"}.getStr) & "</p><div class='receipt-meta'>" &
    detailLine("project_id", lastReceipt{"project_id"}.getStr) &
    detailLine("command_id", lastReceipt{"command_id"}.getStr) &
    detailLine("appels ce tour", countText(lastReceipt{"new_provider_calls"}) &
      " / historique " & countText(lastReceipt{"historical_provider_calls"})) &
    detailLine("versions", "v" & $lastReceipt{"from_version"}.getInt & " → v" &
      $lastReceipt{"to_version"}.getInt) &
    "</div>")
  let delta = lastReceipt{"plan_delta"}
  ## plan_delta may be null/absent (create, ask without revise) — never throw.
  if isPlainObject(delta):
    result.add("<div class='delta-grid'>" &
      "<div><span class='kicker'>PREUVES CONSERVÉES</span>" &
      deltaList(delta{"kept_proofs"}, "aucune") & "</div>" &
      "<div><span class='kicker'>INVALIDÉES</span>" &
      deltaList(delta{"invalidated"}, "aucune") & "</div>" &
      "<div><span class='kicker'>AJOUTÉES / MODIFIÉES</span>" &
      deltaList(delta{"added_or_changed"}, "aucune") & "</div></div>")
  result.add("</section>")

proc costBreakdownPanel(): string =
  let byRole = model{"usage_by_role"}
  if byRole.isNil or byRole.kind != JObject or byRole.len == 0:
    return ""
  var rows = "<div class='role-costs'>"
  for roleName, node in byRole.pairs:
    if node.kind != JObject: continue
    rows.add("<div class='role-cost-row'><strong>" & html(roleName) & "</strong>" &
      "<span>" & html(usageText(node)) & "</span><span>" &
      html("entrée " & countText(node{"prompt_tokens"}) & " · sortie " &
        countText(node{"completion_tokens"}) & " · cache " & countText(node{"cached_tokens"})) &
      "</span></div>")
  rows & "</div>"

proc pendingConfirmationsPanel(): string =
  let confs = safeElems(model{"pending_confirmations"})
  if confs.len == 0: return ""
  result = ""
  for item in confs:
    let cid = item{"request_id"}.getStr(item{"confirm_id"}.getStr)
    let stId = item{"step_id"}.getStr
    let toolNm = item{"tool_name"}.getStr("tool")
    let rsn = item{"reason"}.getStr
    result.add("<section class='confirm-card'>" &
      "<span class='kicker'>CONFIRMATION REQUISE</span>" &
      "<p><code>" & html(toolNm) & "</code> sur étape <code>" & html(stId) & "</code> — " & html(rsn) & "</p>" &
      "<div class='actions'>" &
      button("confirm_approve", "Approuver", "primary", disabled = controlBusy,
        extraAttrs = "data-confirm-id='" & html(cid) & "' data-step-id='" & html(stId) & "' data-tool-name='" & html(toolNm) & "'") &
      button("confirm_deny", "Refuser", "ghost", disabled = controlBusy,
        extraAttrs = "data-confirm-id='" & html(cid) & "' data-step-id='" & html(stId) & "' data-tool-name='" & html(toolNm) & "'") &
      "</div></section>")

proc pendingHumanGatesPanel(): string =
  ## Pure projection of pending_human_gates — no verdict computed in the browser.
  let gates = safeElems(model{"pending_human_gates"})
  if gates.len == 0: return ""
  result = ""
  for item in gates:
    let gid = item{"gate_id"}.getStr
    let stId = item{"step_id"}.getStr
    let rsn = item{"reason"}.getStr
    let canApprove = hasCmd("approve_step")
    let canReject = hasCmd("reject_step")
    result.add("<section class='confirm-card'>" &
      "<span class='kicker'>PORTE HUMAINE</span>" &
      "<p>Étape <code>" & html(stId) & "</code>" &
      (if gid.len > 0: " · <code>" & html(gid) & "</code>" else: "") &
      (if rsn.len > 0: " — " & html(rsn) else: "") & "</p>" &
      "<div class='actions'>" &
      button("human_approve", "Approuver l'étape", "primary",
        disabled = controlBusy or not canApprove,
        extraAttrs = "data-step-id='" & html(stId) & "' data-gate-id='" & html(gid) & "'") &
      button("human_reject", "Rejeter l'étape", "ghost",
        disabled = controlBusy or not canReject,
        extraAttrs = "data-step-id='" & html(stId) & "' data-gate-id='" & html(gid) & "'") &
      "</div></section>")

proc statusStrip(): string =
  let wf = if model{"workflow"}.isNil or model{"workflow"}.kind != JObject:
             newJObject()
           else: model{"workflow"}
  let cost = if model{"cost"}.isNil or model{"cost"}.kind != JObject:
               newJObject()
             else: model{"cost"}
  let active = wf{"active_step"}
  let decision = wf{"next_decision"}.getStr
  let proposal = wf{"engine_proposal"}.getStr
  let lastV = model{"last_verdict"}.getStr
  let activeText =
    if isPlainObject(active):
      active{"id"}.getStr & " — " & active{"title"}.getStr
    else: "aucune"
  let budget =
    if model{"budget"}.isNil or model{"budget"}.kind != JObject: newJObject()
    else: model{"budget"}
  let budgetRem = budget{"remaining_microusd"}.getStr("")
  let budgetBlocked = budget{"blocked"}.getBool(false)
  let budgetUnknown = budget{"unknown_reservations"}.getInt(0)
  result = "<section class='status-strip'>"
  result.add("<div class='strip-head'><div><span class='kicker'>WORKFLOW — " &
    html(currentProjectId()) & "</span><p class='mandate'>" &
    html(wf{"objective"}.getStr(model{"objective"}.getStr)) & "</p></div><div class='controls'>")
  if hasCmd("run"): result.add(button("run", "Exécuter", "primary", disabled = busy))
  if hasCmd("publish_revision"): result.add(button("publish_revision", "Publier révision", "primary", disabled = busy))
  if hasCmd("clarify_framing"): result.add(button("clarify_framing", "Répondre cadrage", "ghost", disabled = busy))
  if hasCmd("attach_typed_recipe"): result.add(button("attach_typed_recipe", "Attacher recette", "ghost", disabled = busy))
  if hasCmd("inspect_candidate"): result.add(button("inspect_candidate", "Inspecter diff", "ghost", disabled = busy))
  if hasCmd("preview_candidate"): result.add(button("preview_candidate", "Prévisualiser", "ghost", disabled = busy))
  if hasCmd("accept_candidate"): result.add(button("accept_candidate", "Accepter candidat", "ghost", disabled = busy))
  if hasCmd("deliver_local"): result.add(button("deliver_local", "Livrer local", "primary", disabled = busy))
  if hasCmd("rollback_local"): result.add(button("rollback_local", "Rollback local", "ghost", disabled = busy))
  if hasCmd("pause_after_step"): result.add(button("pause_after_step", "Pause après étape", "ghost", disabled = busy))
  if hasCmd("pause"):
    let pauseLabel = if model{"pause_requested"}.getBool: "Confirmer la pause" else: "Pause"
    result.add(button("pause", pauseLabel, "ghost", disabled = controlBusy))
  if hasCmd("resume"): result.add(button("resume", "Reprendre", "ghost", disabled = busy))
  if hasCmd("abort"): result.add(button("abort", "Abandonner", "ghost", disabled = controlBusy))
  result.add("</div></div>")
  if model{"pause_requested"}.getBool:
    let detail = if model{"capabilities","worker_active"}.getBool:
        "L’opération en cours doit encore atteindre un point d’arrêt."
      else: "Aucune exécution active détectée. Confirmez la pause avant de reprendre."
    result.add("<p class='control-state' role='status'>Pause demandée · " & detail & "</p>")
  elif model{"paused"}.getBool:
    result.add("<p class='control-state' role='status'>En pause · le moteur attend une intervention.</p>")
  let effect = model{"delivery_effect"}
  if isPlainObject(effect):
    let eid = effect{"effect_id"}.getStr
    let lock = busy or eid.len == 0 or model{"run_lease","status"}.getStr == "active"
    result.add("<section class='recovery-panel'><strong>Livraison à vérifier</strong>" &
      "<p>" & html(effect{"operation"}.getStr & " · " & effect{"phase"}.getStr) &
      "</p><code>" & html(eid) & "</code>")
    if hasCmd("reconcile_delivery"):
      result.add("<p>Vérifier le commit ou l’état initial sans réécrire les fichiers.</p>" &
        button("reconcile_delivery", "Réconcilier", "primary", disabled = lock))
    if hasCmd("restore_delivery"):
      result.add("<p>Rétablir les fichiers partiellement modifiés depuis la sauvegarde après vérification.</p>" &
        button("restore_delivery", "Restaurer les fichiers…", "ghost", disabled = lock))
    result.add("</section>")
  let seal = model{"delivery_seal"}.getStr(model{"local_delivery","seal"}.getStr(""))
  let ws =
    if model{"workspace"}.isNil or model{"workspace"}.kind != JObject: newJObject()
    else: model{"workspace"}
  result.add("<div class='strip-facts'>" &
    detailLine("verdict moteur", verdictLabel(lastV)) &
    detailLine("étape active", activeText) &
    detailLine("prochaine décision", decision) &
    detailLine("sceau livraison", if seal.len > 0: seal else: "aucun") &
    detailLine("source", ws{"source"}.getStr(model{"cwd"}.getStr)) &
    detailLine("candidat", ws{"candidate_ref"}.getStr) &
    detailLine("destination", ws{"destination"}.getStr(model{"worktree"}.getStr)) &
    detailLine("coder prévu/réel",
      model{"coder_mode_intended"}.getStr("-") & " / " &
      model{"coder_mode_actual"}.getStr("-")) &
    detailLine("curseur événements", $model{"cursor"}.getInt) &
    detailLine("jetons / coût", usageText(cost)) &
    detailLine("budget restant",
      if budgetRem.len > 0: budgetRem & " µUSD" &
        (if budgetBlocked: " · BLOQUÉ" else: "") &
        (if budgetUnknown > 0: " · inconnu×" & $budgetUnknown else: "")
      else: "n/a") &
    "</div>")
  let blocked = model{"blocked_reason"}.getStr
  let freshness = model{"proof_freshness"}.getStr
  let candidateOnly = model{"candidate_only"}.getBool
  if blocked.len > 0 or candidateOnly or freshness == "stale" or
     lastV in ["blocked", "failed", "verify_failed"]:
    result.add("<div class='card blocked-panel'><span class='kicker'>PARCOURS BLOQUÉ / CANDIDAT</span>")
    if blocked.len > 0:
      result.add("<p>" & html(blocked) & "</p>")
    result.add(detailLine("freshness preuve", if freshness.len > 0: freshness else: "n/a"))
    result.add(detailLine("arbre accepté", model{"accepted_tree_ref"}.getStr))
    result.add(detailLine("candidat seul", if candidateOnly: "oui" else: "non"))
    result.add(detailLine("livraison", model{"delivery_status"}.getStr))
    result.add("</div>")
  if hasCmd("clarify_framing"):
    let fq = model{"framing_questions"}.getElems
    let qText = if fq.len > 0: fq[0].getStr else: ""
    result.add("<div class='card framing-panel'><span class='kicker'>CADRAGE (RÉPONSE EXPLICITE)</span>")
    if qText.len > 0:
      result.add("<p>" & html(qText) & "</p>")
    result.add("<input id='framing-answer' type='text' placeholder='Réponse obligatoire (pas de défaut)' value='" &
      html(framingAnswerDraft) & "'></div>")
  if hasCmd("preview_candidate") or hasCmd("accept_candidate") or hasCmd("deliver_local"):
    result.add("<div class='card delivery-panel'><span class='kicker'>LIVRAISON — ORACLE / CONFIRMATION</span>" &
      "<input id='oracle-path' type='text' placeholder='Chemin oracle (requis pour prévisualiser)' value='" &
      html(oraclePathDraft) & "'></div>")
  let diffs = model{"delivery_diffs"}.getElems
  if diffs.len > 0:
    result.add("<div class='card'><span class='kicker'>DIFF MULTIFICHIER (" & $diffs.len &
      ")</span><ul class='checks'>")
    for d in diffs:
      let links = d{"obligation_ids"}.getElems.mapIt(it.getStr).join(", ")
      result.add("<li><code>" & html(d{"change"}.getStr) & " " & html(d{"path"}.getStr) &
        "</code> · étape " & html(d{"step_id"}.getStr) &
        (if links.len > 0: " · obligations " & html(links) else: "") & "</li>")
    result.add("</ul></div>")
  let ev = wf{"engine_verdict"}
  if not ev.isNil and ev.kind == JObject and ev{"output_incorrect"}.getBool:
    result.add("<p class='verdict-alert'><strong>Sortie incorrecte :</strong> " &
      html(ev{"incorrect_detail"}.getStr) & "</p>")
  elif proposal.len > 0:
    result.add("<p class='proposal'><strong>Proposition du moteur :</strong> " & html(proposal) & "</p>")
  result.add("<div class='proof-row'>" &
    "<div><span class='kicker'>PREUVES OBTENUES</span>" &
    proofList(wf{"obtained_proofs"}, "aucune preuve") & "</div>" &
    "<div><span class='kicker'>EN ATTENTE DE VÉRIFICATION</span>" &
    deltaList(wf{"awaiting_verification"}, "aucune") & "</div></div>")
  result.add(costBreakdownPanel())
  result.add("</section>")

proc newProjectPanel(): string =
  result = "<section class='intake'>"
  result.add("<h2>Créer ou initialiser un workflow</h2>")
  result.add("<p class='fine'>Crée un projet isolé puis demande un plan au moteur sans lancer d’étapes.</p>")
  result.add("<label class='kicker' for='new-proj-id'>Identifiant projet (optionnel pour nouveau projet)</label>")
  result.add("<input id='new-proj-id' type='text' placeholder='ex. api_facturation' value='" & html(newProjIdDraft) & "'>")
  result.add("<label class='kicker' for='ask-objective'>Demande au projet actif (" & html(currentProjectId()) & ")</label>")
  result.add("<textarea id='ask-objective' rows='3' placeholder='Décrire ce que le projet doit réaliser'>" &
    html(objectiveDraft) & "</textarea><div class='actions'>" &
    button("create_workflow", "Créer workflow", "primary", disabled = busy) &
    button("ask", "Planifier projet actif", "ghost",
      disabled = busy or not (hasCmd("ask_plan") or model{"pending_intent","kind"}.getStr == "ask_plan")) &
    "</div>")
  let intent = model{"pending_intent"}
  if intent != nil and intent.kind == JObject and intent{"kind"}.getStr == "ask_plan":
    result.add("<div class='preview'><span class='kicker'>INTENTION EN ATTENTE</span>" &
      "<p>Planification demandée pour <code>" & html(intent{"project_id"}.getStr) &
      "</code> — objectif : " & html(intent{"objective"}.getStr) &
      "</p><div class='actions'>" &
      button("ask", "Reprendre planification", "primary", disabled = busy) &
      "</div></div>")
  if lastReceipt{"command"}.getStr == "ask_plan":
    let preview = lastReceipt{"preview"}
    if preview.kind == JObject:
      result.add("<div class='preview'><span class='kicker'>APERÇU LOCAL (NON LANCÉ)</span>" &
        "<p>" & html(preview{"summary"}.getStr) & "</p></div>")
  ## M11 §6.1 — first composer: paste/edit draft JSON, validate via engine, publish.
  initComposerDraft()
  let storedDraft = model{"workflow_draft"}
  result.add("<div class='card composer-panel'><span class='kicker'>COMPOSEUR DE WORKFLOW</span>" &
    "<p class='fine'>Brouillon JSON (nœuds prep/coder/verify/decision + depends_on). " &
    "Les arêtes illégales et writers non séquencés sont refusés avant publication.</p>" &
    "<textarea id='workflow-draft' rows='8' placeholder='{\"nodes\":[...]}'>" &
    html(workflowDraftText) & "</textarea><div class='actions'>" &
    button("save_workflow_draft", "Valider / sauver brouillon", "ghost",
      disabled = busy or not hasCmd("save_workflow_draft")) &
    button("reload_workflow_draft", "Recharger le brouillon enregistré", "ghost", disabled = busy) &
    button("publish_workflow_draft", "Publier brouillon", "primary",
      disabled = busy or not hasCmd("publish_workflow_draft")) &
    "</div>")
  if storedDraft != nil and storedDraft.kind == JObject:
    let vok = storedDraft{"validation_ok"}.getBool(false)
    result.add("<p class='fine'>révision brouillon v" & $storedDraft{"draft_revision"}.getInt &
      " · validation " & (if vok: "OK" else: "INVALIDE") & "</p>")
    let edges = storedDraft{"invalid_edges"}.getElems
    if edges.len > 0:
      result.add("<ul class='checks'>")
      for e in edges:
        result.add("<li><code>" & html(e{"from"}.getStr) & " → " & html(e{"to"}.getStr) &
          "</code> · " & html(e{"reason"}.getStr) & "</li>")
      result.add("</ul>")
  result.add("</div>")
  result.add("</section>")

proc composerKindLabel(kind: string): string =
  case kind
  of "prep": "Préparation"
  of "coder": "Agent codeur"
  of "verify": "Contrôle"
  of "decision": "Décision"
  else: kind

proc composerWorkbench(): string =
  initComposerDraft()
  let draft = currentComposerDraft()
  let malformed = visualDraftError(draft)
  let locked = busy or not hasCmd("save_workflow_draft") or
    draftPlanVersion != model{"current_plan_version"}.getInt
  let dirty = composerDirty()
  let stored = model{"workflow_draft"}
  let outdated = stored{"draft_revision"}.getInt != draftRevision
  let canPublish = not locked and not dirty and not outdated and hasCmd("publish_workflow_draft")
  let status = if locked: "VERROUILLÉ / PLAN OBSOLÈTE"
    elif outdated: "RÉVISION DISTANTE MODIFIÉE"
    elif dirty: "MODIFICATIONS LOCALES"
    elif stored{"validation_ok"}.getBool: "VALIDÉ PAR LE MOTEUR"
    elif draftRevision > 0: "INVALIDE / À CORRIGER"
    else: "BROUILLON NON ENREGISTRÉ"
  result = "<section class='composer-shell' data-project='" & html(currentProjectId()) & "'><header class='composer-head'><div><span class='kicker'>NIMFACTORY / GRAPH LAB</span><h2>Compositeur de workflows</h2><p>" &
    html(currentProjectId()) & " · plan v" & $draftPlanVersion & " · brouillon r" & $draftRevision & "</p></div><div class='composer-toolbar'>" &
    button("composer_expert", (if composerExpert: "Vue graphique" else: "JSON expert"), "ghost", disabled = busy) &
    button("reload_workflow_draft", "Recharger", "ghost", disabled = busy) &
    button("save_workflow_draft", "Valider / enregistrer", "primary", disabled = locked or outdated) &
    button("publish_workflow_draft", "Publier", "primary", disabled = not canPublish) & "</div></header>" &
    "<div class='composer-state'><strong>" & html(status) & "</strong><span>" & html(composerNotice) & "</span></div>"
  if draftPlanVersion != model{"current_plan_version"}.getInt and not outdated and not busy:
    result.add("<div class='composer-state'>" & button("composer_rebase", "Rebaser le brouillon sur le plan courant", "ghost", disabled = not hasCmd("save_workflow_draft")) &
      "<span>Nouvelle validation obligatoire avant publication.</span></div>")
  if composerExpert or malformed.len > 0:
    if malformed.len > 0: result.add("<p class='composer-state'>JSON non représentable : " & html(malformed) & "</p>")
    result.add("<textarea class='composer-expert' id='workflow-draft' aria-label='Brouillon JSON'>" &
      html(workflowDraftText) & "</textarea></section>")
    return
  let positions = composerLayout(draft)
  let nodes = composerNodes(draft)
  var width = 840
  var height = 460
  for pos in positions:
    width = max(width, pos.x + ComposerNodeWidth + 40)
    height = max(height, pos.y + ComposerNodeHeight + 40)
  var arrows = "<svg class='composer-wires' width='" & $width & "' height='" & $height &
    "' aria-hidden='true'><defs><marker id='wire-arrow' markerWidth='7' markerHeight='7' refX='6' refY='3' orient='auto'><path d='M0 0 L6 3 L0 6Z' fill='currentColor'/></marker></defs>"
  for dest in positions:
    let n = composerNode(draft,dest.id)
    for dep in n["depends_on"]:
      for src in positions:
        if src.id != dep.getStr: continue
        let x1 = src.x + ComposerNodeWidth
        let y1 = src.y + 75
        let x2 = dest.x
        let y2 = dest.y + 75
        let bend = max(32, abs(x2-x1) div 2)
        var cls = "composer-wire"
        if not dirty and not outdated:
          for edge in stored{"invalid_edges"}.getElems:
            if edge{"from"}.getStr == src.id and edge{"to"}.getStr == dest.id:
              cls.add(" invalid")
        arrows.add("<path class='" & cls & "' d='M" & $x1 & " " & $y1 &
          " C" & $(x1+bend) & " " & $y1 & " " & $(x2-bend) & " " & $y2 &
          " " & $x2 & " " & $y2 & "' marker-end='url(#wire-arrow)'/>")
  arrows.add("</svg>")
  let blocked = locked or outdated
  result.add("<div class='composer-body'><aside class='composer-palette'><span class='kicker'>BIBLIOTHÈQUE</span>")
  for kind in ComposerKinds:
    result.add(button("composer_add", "+ " & composerKindLabel(kind), "composer-kind " & kind,
      disabled = blocked or nodes.len >= ComposerMaxNodes, extraAttrs = "data-kind='" & kind & "'"))
  result.add("<p class='fine'>Reliez une sortie à une entrée. Les écrivains doivent rester séquencés.</p>" &
    button("composer_autolayout", "Ranger automatiquement", "ghost", disabled = blocked) &
    button("composer_cancel_link", "Annuler la connexion", "ghost", disabled = composerFrom.len == 0))
  if nodes.len == 0 and model{"typed_recipe","nodes"}.getElems.len > 0:
    result.add(button("composer_import", "Importer la recette active", "ghost", disabled = blocked))
  result.add("</aside><div class='composer-stage'><div class='composer-stagebar'><span>" & $nodes.len &
    " nœuds · dépendances orientées</span><span>" & html(if composerFrom.len > 0: "Sortie : " & composerFrom else: "Sélectionner un nœud") &
    "</span></div><div class='composer-scroll'><div class='composer-canvas' style='width:" & $width &
    "px;height:" & $height & "px'>" & arrows)
  if nodes.len == 0:
    result.add("<div class='composer-empty'><strong>Construire un workflow</strong><p>Ajoutez des nœuds depuis la bibliothèque.</p></div>")
  for pos in positions:
    let n = composerNode(draft,pos.id)
    let kind = n{"kind"}.getStr
    let safeKind = if kind in ComposerKinds: kind else: "unknown"
    let attr = "data-node='" & html(pos.id) & "'"
    result.add("<article class='composer-node " & safeKind & (if pos.id == composerSelected: " selected" else: "") &
      "' " & attr & " style='left:" & $pos.x & "px;top:" & $pos.y & "px'>" &
      "<div class='composer-node-head'>" & button("composer_select", composerKindLabel(kind), "composer-select",
        active = pos.id == composerSelected, extraAttrs = attr) &
      "<button type='button' class='composer-grip' aria-label='Déplacer " & html(pos.id) & "' title='Déplacer' " &
      (if blocked: "disabled" else: "") & ">⠿</button></div><strong>" & html(n{"title"}.getStr(pos.id)) & "</strong><code>" &
      html(pos.id) & "</code><div class='composer-ports'>" &
      button("composer_in", "Entrée", "composer-port in", disabled = blocked or composerFrom.len == 0 or composerFrom == pos.id, extraAttrs = attr) &
      button("composer_out", "Sortie", "composer-port out", active = composerFrom == pos.id, disabled = blocked, extraAttrs = attr) &
      "</div></article>")
  result.add("</div></div></div><aside class='composer-inspector'><span class='kicker'>INSPECTEUR</span>")
  let n = composerNode(draft,composerSelected)
  if n.isNil: result.add("<p class='fine'>Sélectionnez un nœud pour modifier son mandat et ses limites.</p>")
  else:
    let attr = "data-node='" & html(composerSelected) & "'"
    result.add("<h3>" & html(composerSelected) & "</h3><label for='composer-title'>Titre</label>" &
      "<input id='composer-title' value='" & html(composerTitle) & "'><label for='composer-goal'>Mandat / objectif</label>" &
      "<textarea id='composer-goal' rows='3'>" & html(composerGoal) & "</textarea>" &
      "<label for='composer-config'>Paramètres du contrat (JSON)</label><textarea id='composer-config' rows='9'>" &
      html(composerConfig) & "</textarea><p class='fine'>mandate : capacités, fichiers, exclusions, execution_mode. limits : max_steps, max_tokens, timeout_ms, budget_microusd. Ports et spécialiste selon contrat.</p>" &
      button("composer_apply", "Appliquer au brouillon", "primary", disabled = blocked) &
      button("composer_discard_form", "Annuler la saisie", "ghost") &
      "<h4>Dépendances entrantes</h4>")
    for dep in n["depends_on"]:
      result.add("<div class='composer-dependency'><code>" & html(dep.getStr) & "</code>" &
        button("composer_unlink", "Retirer", "ghost", disabled = blocked,
          extraAttrs = "data-from='" & html(dep.getStr) & "'") & "</div>")
    result.add("<div class='composer-nudge' aria-label='Déplacement clavier'>")
    for direction in ["left","right","up","down"]:
      let label = case direction
        of "left": "←"
        of "right": "→"
        of "up": "↑"
        else: "↓"
      result.add(button("composer_nudge", label, "ghost", disabled = blocked, extraAttrs = "data-dir='" & direction & "'"))
    result.add("</div>" & button("composer_remove", "Supprimer le nœud", "ghost", disabled = blocked, extraAttrs = attr))
  result.add("</aside></div><footer class='composer-foot'><div><span class='kicker'>VALIDATION SERVEUR</span>")
  if dirty or outdated:
    result.add("<p>Validation à refaire. Les anciens diagnostics ne décrivent pas ce brouillon.</p>")
  elif draftRevision > 0:
    for error in stored{"validation_errors"}.getElems:
      result.add("<p class='composer-error'>" & html(error.getStr) & "</p>")
    if stored{"validation_ok"}.getBool: result.add("<p>Recette validée. Publication explicite requise.</p>")
  else: result.add("<p>Non évalué.</p>")
  result.add("</div><span>La publication prépare une recette, elle ne lance pas un run.</span></footer></section>")

proc revisePanel(): string =
  let caps = model{"capabilities"}
  let pending = caps{"revise_plan_pending"}.getBool
  let cls = if pending: "revise pending" else: "revise"
  result = "<section class='" & cls & "'>"
  if pending:
    result.add("<span class='kicker'>RÉVISION DEMANDÉE — " &
      html(caps{"revise_plan_step_id"}.getStr) & "</span>")
    result.add("<p>" & html(caps{"revise_plan_reason"}.getStr) & "</p>")
  else:
    result.add("<span class='kicker'>PRÉCISER / RÉVISER LE PLAN v" &
      $model{"current_plan_version"}.getInt & "</span>")
  result.add("<div class='revise-row'>" &
    "<input id='revise-input' type='text' placeholder='Nouvelle consigne ou levée de blocage' value='" &
    html(refinementDraft) & "'>" &
    button("revise", "Réviser le plan", "ghost", disabled = busy or not hasCmd("revise_plan")) &
    "</div></section>")

proc graph(): string =
  let steps = graphNodes()
  let refinements = model{"refinements"}.getElems
  let mandate = if refinements.len > 0: refinements[^1].getStr else: model{"objective"}.getStr
  if steps.len == 0:
    return "<section class='empty'><span class='kicker'>AUCUNE ÉTAPE</span><p>Aucun plan pour <code>" &
      html(currentProjectId()) & "</code>. Utilisez l’onglet Nouveau pour générer un plan.</p></section>"
  var framingHtml = ""
  let fq = model{"framing_questions"}.getElems
  if fq.len > 0:
    framingHtml = "<div class='framing'><span class='kicker'>QUESTIONS BLOQUANTES</span><ul>"
    for q in fq: framingHtml.add("<li>" & html(q.getStr) & "</li>")
    framingHtml.add("</ul></div>")
  let optional = model{"optional_questions"}.getElems
  if optional.len > 0:
    framingHtml.add("<div class='framing'><span class='kicker'>CHOIX FACULTATIFS (NON BLOQUANTS)</span><ul>")
    for q in optional:
      framingHtml.add("<li><strong>" & html(q{"id"}.getStr) & " : " & html(q{"question"}.getStr) &
        "</strong><br>Hypothèse sans réponse : " & html(q{"assumption"}.getStr) & "</li>")
    framingHtml.add("</ul><p class='fine'>Répondre par Préciser / Réviser le plan, ou poursuivre avec les hypothèses.</p></div>")
  let hyp = model{"retained_hypothesis"}.getStr
  if hyp.len > 0:
    framingHtml.add("<p class='hypothesis'><strong>Hypothèse retenue :</strong> " & html(hyp) & "</p>")
  let qStatus = model{"qualify_status"}.getStr
  if qStatus.len > 0:
    framingHtml.add("<p class='fine'>Qualification : <code>" & html(qStatus) & "</code> · " &
      html(model{"stop_reason"}.getStr) & "</p>")
  let race = model{"race_receipt"}
  if race != nil and race.kind == JObject:
    let tracks = race{"tracks"}.getElems
    framingHtml.add("<p class='fine'>Course : <code>" & html(race{"receipt_id"}.getStr) &
      "</code> · " & $tracks.len & " pistes · replay side-effects=" &
      $(race{"side_effects_on_replay"}.getBool(false)) & "</p>")
  let improve = model{"recipe_improvement"}
  if improve != nil and improve.kind == JObject:
    framingHtml.add("<p class='fine'>Amélioration : <code>" &
      html(improve{"proposal_id"}.getStr) & "</code> · " &
      html(improve{"status"}.getStr) &
      " · auto-promote interdit</p>")
  var rows = ""
  for step in steps:
    let id = step{"id"}.getStr
    let deps = step{"depends_on"}.getElems.mapIt(it.getStr)
    let depText = if deps.len > 0: "après " & deps.join(", ") else: "racine"
    let cls = if id == selection: "node selected" else: "node"
    let kind = step{"kind"}.getStr
    let target = step{"change","target_file"}.getStr
    let tree = step{"accepted_tree_hash"}.getStr
    let proof = if tree.len >= 8: tree[0..7] else: "non prouvé"
    let state = step{"status"}.getStr
    let stateClass = if state in ["blocked", "interrupted", "aborted", "invalidated"]: "st attn" else: "st"
    let metaExtra =
      if kind.len > 0: kind & " · " & depText
      else: depText & " · " & target & " · " & proof
    let title = step{"title"}.getStr(step{"mandate_goal"}.getStr)
    let group = step{"group_path"}.getElems.mapIt(it.getStr).join(" / ")
    rows.add("<button type='button' class='" & cls & "' data-action='select' data-step='" & html(id) & "'>" &
      "<span class='row'><b>" & html(id) & "</b><span class='" & stateClass & "'>" & html(verdictLabel(state)) & "</span></span>" &
      "<span class='title'>" & html(title) & "</span>" &
      "<span class='meta'>" & html((if group.len > 0: group & " · " else: "") & metaExtra) & "</span>" &
      "<span class='task-usage'>" & html(usageText(step{"usage"})) & "</span></button>")
  let headLabel =
    if safeElems(model{"recipe_nodes"}).len > 0:
      "RECETTE TYPÉE v" & $model{"typed_recipe","version"}.getInt(model{"qualified_execution","recipe_version"}.getInt)
    else: "MANDAT v" & $model{"current_plan_version"}.getInt
  "<section class='graph'><div class='graph-head'><span class='kicker'>" & headLabel &
    "</span><p class='mandate'>" & html(mandate) &
    "</p>" & framingHtml & "</div>" & rows & "</section>"

proc inspector(step: JsonNode): string =
  if step.isNil or step.kind != JObject: return "<section class='detail'><p>Sélectionnez une étape.</p></section>"
  let tree = step{"accepted_tree_hash"}.getStr
  let verify = step{"verify","message"}.getStr
  let controls = step{"controls_executed"}.getElems
  var ctrlHtml = ""
  if controls.len > 0:
    ctrlHtml = "<div class='card'><span class='kicker'>CONTRÔLES EXÉCUTÉS (" & $controls.len & ")</span><ul class='checks'>"
    for c in controls:
      let st = c{"status"}.getStr
      let cname = c{"check_id"}.getStr(c{"name"}.getStr)
      ctrlHtml.add("<li><code>" & html(cname) & "</code> · <b>" & html(controlResultLabel(st)) &
        "</b> · " & html(c{"message"}.getStr(c{"observation"}.getStr)) & "</li>")
    ctrlHtml.add("</ul></div>")
  var toolHtml = ""
  let tools = step{"tool_calls"}.getElems
  if tools.len > 0:
    toolHtml = "<div class='card'><span class='kicker'>APPELS OUTILS OBSERVÉS</span><ul class='checks'>"
    for t in tools:
      toolHtml.add("<li><code>" & html(t{"name"}.getStr) & "</code> · " &
        html(t{"mode"}.getStr("observed")) & "</li>")
    toolHtml.add("</ul></div>")
  var evidenceHtml = ""
  let evidence = step{"evidence"}.getElems
  if evidence.len > 0:
    evidenceHtml = "<div class='card'><span class='kicker'>PREUVES / ÉVIDENCE</span><pre><code>" &
      html(pretty(%evidence)) & "</code></pre></div>"
  let mandateGoal = step{"mandate_goal"}.getStr(step{"mandate","goal"}.getStr)
  let reassignHtml =
    if hasCmd("reassign_step"):
      "<div class='card'><span class='kicker'>RÉAFFECTER L’ÉTAPE</span>" &
      "<div class='inline-form'>" &
      "<input id='reassign-role' type='text' placeholder='role' value='" & html(reassignRoleDraft) & "'>" &
      "<input id='reassign-owner' type='text' placeholder='assigned_to' value='" & html(reassignOwnerDraft) & "'>" &
      button("reassign_step", "Réaffecter", "ghost", disabled = busy) &
      "</div></div>"
    else: ""
  "<section class='detail'><div class='card'>" &
    "<span class='kicker'>PREUVE ET STATUT</span>" &
    detailLine("état", verdictLabel(step{"status"}.getStr)) &
    detailLine("kind", step{"kind"}.getStr) &
    detailLine("mandat", mandateGoal) &
    detailLine("sous-plan", step{"group_path"}.getElems.mapIt(it.getStr).join(" / ")) &
    detailLine("objectif local", step{"task_goal"}.getStr) &
    detailLine("mode", step{"execution_mode"}.getStr) &
    detailLine("profil agent", (if step{"agent_profile"} == nil: "défaut moteur" else: $step{"agent_profile"})) &
    detailLine("périmètre", step{"target_files"}.getElems.mapIt(it.getStr).join(", ")) &
    detailLine("jetons / coût", usageText(step{"usage"})) &
    detailLine("stop", step{"stop_reason"}.getStr) &
    detailLine("cible", step{"change","target_file"}.getStr) &
    detailLine("arbre prouvé", if tree.len > 0: tree else: "non prouvé") &
    detailLine("vérification", verify) &
    detailLine("code refus", step{"refuse_code"}.getStr) &
    "</div>" & toolHtml & evidenceHtml & ctrlHtml & reassignHtml & "</section>"

proc ideDiff(body: string): string =
  result = "<div class='ide-diff'>"
  if body.len == 0: result.add("<p>Aucun diff enregistré pour cette étape.</p>")
  else:
    for line in body.splitLines():
      let cls = if line.startsWith("+"): "plus" elif line.startsWith("-"): "minus" else: ""
      result.add("<div class='ln " & cls & "'>" & html(line) & "</div>")
  result.add("</div>")

proc ideWorkbench(step: JsonNode): string =
  let path = ideFile{"path"}.getStr
  let stale = ideZone == "candidate" and path.len > 0 and
    (ideFile{"tree_hash"}.getStr != model{"workspace","candidate_hash"}.getStr or
     ideFile{"plan_version"}.getInt != model{"current_plan_version"}.getInt)
  let editable = ideZone == "candidate" and path.len > 0 and not stale and
    hasCmd("edit_candidate_file") and not busy
  var files = ""
  var lastDir = "\x00"
  for f in ideFilesModel{"files"}.getElems:
    let rel = f{"path"}.getStr
    if ideFilter.len > 0 and ideFilter.toLowerAscii notin rel.toLowerAscii: continue
    let parent = if '/' in rel: rel[0 ..< rel.rfind('/')] else: "."
    if parent != lastDir:
      files.add("<div class='ide-folder'>" & html(parent & "/") & "</div>")
      lastDir = parent
    let readable = f{"readable"}.getBool
    files.add(button("ide_open", rel.split('/')[^1], "ide-file",
      active = path == rel, disabled = not readable or ideSaving,
      extraAttrs = "data-path='" & html(rel) & "' title='" & html(rel) & "'"))
  if files.len == 0: files = "<p class='ide-empty'>Aucun fichier visible.</p>"
  if ideFilesModel{"truncated"}.getBool:
    files.add("<p class='ide-empty'>Liste limitée. Certains fichiers ne sont pas affichés.</p>")
  let badge = if stale: "VERSION OBSOLÈTE" elif ideDirty(): "MODIFIÉ" elif editable: "CANDIDAT · ÉDITABLE" else: "LECTURE SEULE"
  var tabHtml = "<div class='ide-open-tabs' role='group' aria-label='Fichiers ouverts'>"
  for opened in ideTabs:
    tabHtml.add("<div class='ide-open-tab'>" & button("ide_open", opened.split('/')[^1], "ide-tab",
      active = opened == path, disabled = ideSaving, extraAttrs = "data-path='" & html(opened) & "' title='" & html(opened) & "'") &
      button("ide_close", "×", "ide-tab-close", disabled = ideSaving, extraAttrs = "data-path='" & html(opened) & "' aria-label='Fermer " & html(opened) & "'") & "</div>")
  tabHtml.add("</div>")
  var editorHtml = "<div class='ide-empty-main'><strong>Ouvrir un fichier</strong><p>Choisissez une source ou un candidat dans l'explorateur.</p></div>"
  if path.len > 0:
    var numbers = ""
    for i in 1..min(5000, ideText.count('\n') + 1):
      numbers.add($i & "\n")
    editorHtml = "<div class='ide-codewrap'><pre class='ide-gutter' aria-hidden='true'>" & numbers &
      "</pre><div class='ide-text-stack'><pre id='ide-highlight' aria-hidden='true'>\n" & highlightCode(ideText, path) & "\n</pre>" &
      "<textarea id='ide-content' spellcheck='false' wrap='off' aria-label='Éditeur de code' " &
      (if editable: "" else: "readonly ") & ">\n" & html(ideText) & "</textarea></div></div>"
  var bottom = ""
  if idePanel == "diff":
    bottom = "<p class='ide-small'>Diff enregistré · " & html(step{"id"}.getStr) & "</p>" & ideDiff(stepDiff(step))
  elif idePanel == "search":
    bottom = "<div class='ide-searchbar'><input id='ide-search' placeholder='Rechercher dans les fichiers' value='" & html(ideSearchQuery) & "'>" &
      button("ide_search", "Rechercher", "secondary", disabled = ideSaving) & "</div><p class='ide-small'>" & html(ideSearchState) & "</p>"
    for hit in ideSearchModel{"matches"}.getElems:
      bottom.add(button("ide_hit", hit{"path"}.getStr & ":" & $hit{"line"}.getInt & " · " & hit{"text"}.getStr, "ide-hit",
        extraAttrs = "data-path='" & html(hit{"path"}.getStr) & "' data-line='" & $hit{"line"}.getInt & "'"))
    if ideSearchModel{"truncated"}.getBool: bottom.add("<p class='ide-small'>Recherche partielle : limite atteinte.</p>")
  elif idePanel == "journal":
    for e in model{"events"}.getElems:
      bottom.add("<div class='ide-event'><code>" & html(e{"kind"}.getStr) &
        "</code><span>" & html($e) & "</span></div>")
    if bottom.len == 0: bottom = "<p>Aucun événement enregistré.</p>"
  else:
    for st in graphNodes():
      for check in st{"verify","check_results"}.getElems:
        bottom.add("<div class='ide-event'><code>" & html(st{"id"}.getStr & " / " & check{"check_id"}.getStr) &
          "</code><strong>" & html(check{"status"}.getStr & " · " & check{"outcome"}.getStr) &
          "</strong><span>" & html(check{"diagnostic"}.getStr) & "</span></div>")
    if bottom.len == 0: bottom = "<p>Aucun diagnostic de contrôle enregistré.</p>"
  var panelTabs = ""
  for item in ["diagnostics", "diff", "journal", "search"]:
    panelTabs.add(button("ide_panel", (if item == "search": "Recherche" else: item), "tab", active = idePanel == item,
      extraAttrs = "data-panel='" & item & "'"))
  "<section class='ide-shell'><header class='ide-title'><div><span class='kicker'>NIMFACTORY / STUDIO</span><h2>Atelier de code</h2></div>" &
    "<div class='ide-title-meta'><code>" & html(currentProjectId()) & "</code><span>PLAN v" &
    $model{"current_plan_version"}.getInt & "</span></div></header>" &
    "<div class='ide-layout'><aside class='ide-explorer'><div class='ide-heading'>EXPLORATEUR</div><div class='ide-zones'>" &
    button("ide_zone", "Source", "ghost", active = ideZone == "source", extraAttrs = "data-zone='source'") &
    button("ide_zone", "Candidat", "ghost", active = ideZone == "candidate", extraAttrs = "data-zone='candidate'") &
    "</div><div class='ide-filter'><input id='ide-filter' placeholder='Filtrer les fichiers' value='" & html(ideFilter) & "'>" &
    button("ide_filter", "Filtrer", "ghost") & "</div>" &
    "<div class='ide-files'>" & files & "</div>" &
    button("ide_reload", "Actualiser", "ghost", disabled = ideSaving) & "</aside>" &
    "<div class='ide-main'>" & tabHtml & "<div class='ide-filebar'><code>" & html(if path.len > 0: path else: "Aucun fichier") & "</code>" &
    "<span>" & html(badge) & "</span></div>" & editorHtml &
    "<div class='ide-actions'><span>" & html(ideState) & "</span>" &
    button("ide_discard", "Abandonner le brouillon", "ghost", disabled = ideSaving or path.len == 0) &
    button("ide_save", "Enregistrer le candidat", "primary", disabled = not editable or ideSaving) &
    "</div><div class='ide-console'><div class='ide-console-tabs'>" & panelTabs &
    "</div><div class='ide-console-body'>" & bottom & "</div></div></div></div>" &
    "<footer class='ide-status'><span>" & html(ideZone) & " · " & $ideFilesModel{"files"}.getElems.len &
    " fichiers</span><span>" & html(model{"delivery_status"}.getStr("non livré")) &
    "</span><span>UTF-8 · " & $ideText.len & " octets</span></footer></section>"

proc editor(step: JsonNode): string =
  let path = step{"change","target_file"}.getStr
  let diffBody = stepDiff(step)
  let srcBody =
    if sourceState == "ready": sourceBody
    elif sourceState == "loading": "Chargement de l’arbre accepté…"
    else: "Source vérifiée indisponible pour cette étape."
  var tabs = "<div class='tabs'>"
  for t in [diff, source, receipt]:
    if step.hasTab(t):
      tabs.add(button("tab", $t, "tab", active = (tab == t), extraAttrs = "data-tab='" & $t & "'"))
  tabs.add("</div>")
  let body = case tab
    of diff: "<pre><code>" & html(if diffBody.len > 0: diffBody else: "(aucun diff)") & "</code></pre>"
    of source: "<pre><code>" & html(srcBody) & "</code></pre>"
    of receipt: "<pre><code>" & html(pretty(step{"verify"})) & "</code></pre>"
  var editHtml = ""
  if hasCmd("edit_candidate_file"):
    if editPlanVersion < 0:
      editBaseHash = model{"workspace","candidate_hash"}.getStr
      editBaseRef = model{"workspace","candidate_ref"}.getStr
      editPlanVersion = model{"current_plan_version"}.getInt
      # Never seed a new edit with the contents of a different proof tree.
      if tab == source and sourceState == "ready" and
         step{"accepted_tree_hash"}.getStr == editBaseHash:
        editPathDraft = path
        editContentDraft = sourceBody
    let defaultPath = editPathDraft
    let defaultContent = editContentDraft
    editHtml = "<div class='card edit-panel'><span class='kicker'>ÉDITION CANDIDAT (EFFET MOTEUR)</span>" &
      "<p class='fine'>Écriture versionnée sur l’arbre candidat · invalide les preuves · " &
      "base hash + plan version contrôlés.</p>" &
      "<input id='edit-path' type='text' placeholder='chemin relatif' value='" & html(defaultPath) & "'>" &
      "<textarea id='edit-content' rows='6' placeholder='contenu'>" & html(defaultContent) & "</textarea>" &
      button("edit_candidate_file", "Enregistrer édition", "primary", disabled = busy) &
      "</div>"
  "<section class='editor'><div class='ed-head'><span>" & html(path) & "</span>" & tabs & "</div>" &
    body & editHtml & "</section>"

proc parcoursPanel(): string =
  let pc = model{"parcours"}
  if pc.isNil or pc.kind != JObject: return ""
  var stages = "<div class='parcours-stages'>"
  for st in pc{"stages"}.getElems:
    let id = st{"id"}.getStr
    var cls = "parcours-stage"
    if st{"present"}.getBool: cls.add(" present")
    if st{"current"}.getBool: cls.add(" current")
    if highlight == id or highlight == st{"focus","highlight"}.getStr: cls.add(" focus")
    stages.add("<button type='button' class='" & cls & "' data-action='parcours_stage' data-stage='" &
      html(id) & "'>" & html(st{"label"}.getStr) & "</button>")
  stages.add("</div>")
  let cockpit = pc{"cockpit"}
  var cockHtml = ""
  if cockpit.kind == JObject:
    cockHtml = "<div class='parcours-cockpit'>" &
      detailLine("étape parcours", cockpit{"mission","timeline_status"}.getStr) &
      detailLine("verdict", cockpit{"mission","stop_reason"}.getStr) &
      detailLine("worker", if cockpit{"capability","worker_active"}.getBool: "actif" else: "inactif") &
      "</div>"
  let patch = pc{"patch"}
  var patchHtml = ""
  if patch.kind == JObject and patch{"has_patch_proposal"}.getBool:
    patchHtml = "<div class='parcours-patch'><span class='kicker'>OBSERVABILITÉ PATCH</span>" &
      detailLine("revue", patch{"patch_review_decision"}.getStr) &
      detailLine("tests", patch{"test_status"}.getStr) &
      detailLine("approbation", if patch{"approval_required"}.getBool: "requise" else: "non") &
      "</div>"
  let events = model{"events"}.getElems
  let items = pc{"items"}.getElems
  var journal = "<div class='journal-list'>"
  if items.len == 0 and events.len == 0:
    journal.add("<p class='fine'>Aucun événement moteur pour ce parcours.</p>")
  else:
    let source = if items.len > 0: items else: events
    let startIdx = if showAllEvents: 0 else: max(0, source.len - 6)
    for i in countdown(source.high, startIdx):
      let e = source[i]
      let stage = e{"stage"}.getStr
      let kind = e{"kind"}.getStr
      let stepId = e{"step_id"}.getStr
      let label = e{"label"}.getStr(kind)
      let cls = if stage.len > 0: "ev stage-" & stage else: "ev"
      journal.add("<button type='button' class='" & cls & "' data-action='parcours_event' data-seq='" &
        $e{"seq"}.getBiggestInt & "' data-stage='" & html(stage) & "' data-step='" & html(stepId) & "'>" &
        "<span class='evnum'>" & $e{"seq"}.getBiggestInt & "</span>" &
        "<strong>" & html(if label.len > 0: label else: kind) & "</strong>" &
        "<span class='evkind'>" & html(if stage.len > 0: stage else: stepId) & "</span></button>")
  journal.add("</div>")
  var more = ""
  if (items.len > 6) or (items.len == 0 and events.len > 6):
    more = button("journal_toggle", if showAllEvents: "Réduire" else: "Voir tout", "more")
  "<section class='parcours" & (if highlight.len > 0: " hl-" & html(highlight) else: "") & "'>" &
    "<div class='parcours-head'><span class='kicker'>PARCOURS MOTEUR</span>" &
    "<span class='fine'>proposition → diff → revue → résultat → reprise</span>" & more & "</div>" &
    stages & cockHtml & patchHtml & journal & "</section>"

proc planHistory(): string =
  let plans = model{"plan_versions"}.getElems
  if plans.len == 0: return "<p class='fine'>Aucune version de plan enregistrée.</p>"
  var rows = "<section class='plans'>"
  for p in plans:
    let active = p{"version"}.getInt == model{"current_plan_version"}.getInt
    let cls = if active: "plan current" else: "plan"
    rows.add("<article class='" & cls & "'><h3>Version v" & $p{"version"}.getInt &
      "</h3><p>" & html(p{"summary"}.getStr) & "</p></article>")
  rows & "</section>"

proc providerRate(rate: string): string =
  if rate.len == 0 or not rate.allCharsInSet({'0'..'9'}): return "Inconnu"
  let padded = repeat('0', max(0, 7 - rate.len)) & rate
  var fractional = padded[^6 .. ^1]
  while fractional.len > 0 and fractional[^1] == '0': fractional.setLen(fractional.len - 1)
  padded[0 ..< padded.len - 6] &
    (if fractional.len > 0: "," & fractional else: "") & " USD/M"

proc providersPanel(): string =
  result = "<section class='panel providers-panel'><h1>Fournisseurs et modèles</h1>" &
    "<p>Configuration globale : fournisseur <strong>" & html(providerView{"active_provider"}.getStr) &
    "</strong> · modèle " & html(providerView{"active_model"}.getStr("non sélectionné")) &
    " · endpoint " & html(providerView{"active_base_url"}.getStr("non configuré")) &
    ". Cette vue consulte le catalogue enregistré ; elle ne lance aucune inférence.</p>" &
    button("providers_reload", "Relire le catalogue", "secondary")
  if providerState == "loading": result.add("<p role='status'>Lecture du catalogue…</p>")
  elif providerState == "error": result.add("<p role='alert'>Catalogue indisponible.</p>")
  elif not providerView{"catalogue", "ok"}.getBool(true):
    result.add("<p role='alert'>" & html(providerView{"catalogue", "message"}.getStr) & "</p>")
  result.add("<div class='provider-filters' aria-label='Filtrer les fournisseurs'>" &
    button("provider_filter", "Tous", "secondary", active = providerFilter.len == 0,
      extraAttrs = "data-provider=''"))
  for item in safeElems(providerView{"providers"}):
    let id = item{"id"}.getStr
    result.add(button("provider_filter", item{"label"}.getStr(id), "secondary",
      active = providerFilter == id, extraAttrs = "data-provider='" & html(id) & "'"))
  result.add("</div><h2>Méthodes de découverte</h2><table><thead><tr>" &
    "<th>Fournisseur</th><th>Protocole</th><th>Tarifs</th></tr></thead><tbody>")
  for item in safeElems(providerView{"providers"}):
    let id = item{"id"}.getStr
    if providerFilter.len > 0 and providerFilter != id: continue
    result.add("<tr><td>" & html(item{"label"}.getStr(id)) & "</td><td>" &
      html(item{"protocol"}.getStr) & "</td><td>" & html(item{"pricing_method"}.getStr) & "</td></tr>")
  result.add("</tbody></table><h2>Modèles du catalogue</h2>" &
    "<p class='fine'>Prix en USD par million de jetons. Un prix absent ou périmé est inconnu. " &
    "Les estimations ne sont pas une facture et ne déduisent pas les crédits d'abonnement.</p>" &
    "<div class='provider-models'><table><thead><tr><th>Modèle</th><th>Fournisseur / endpoint</th>" &
    "<th>Entrée</th><th>Sortie</th><th>Cache</th><th>Source / validité</th></tr></thead><tbody>")
  var count = 0
  var total = 0
  for row in safeElems(providerView{"catalogue", "models"}):
    if providerFilter.len > 0 and row{"provider"}.getStr != providerFilter: continue
    inc total
    if count >= 200: continue
    inc count
    let price = row{"effective_pricing"}
    let known = price{"status"}.getStr == "known"
    result.add("<tr><td>" & html(row{"id"}.getStr) & "</td><td>" & html(row{"provider"}.getStr) &
      "<br><span class='fine'>" & html(row{"base_url"}.getStr) & "</span>" &
      "</td><td>" & (if known: html(providerRate(price{"input"}.getStr)) else: "Inconnu") &
      "</td><td>" & (if known: html(providerRate(price{"output"}.getStr)) else: "Inconnu") &
      "</td><td>" & (if known: html(providerRate(price{"cached_input"}.getStr)) else: "Inconnu") &
      "</td><td>" & html(price{"source_url"}.getStr) & "<br>" &
      html(if known: price{"expires_at"}.getStr else: price{"reason"}.getStr("Tarif indisponible")) &
      "</td></tr>")
  result.add("</tbody></table></div>")
  if total == 0:
    result.add("<p>Aucun modèle enregistré pour cette sélection. Actualisez le catalogue avec la commande providers refresh.</p>")
  elif total > count:
    result.add("<p>" & $count & " modèles affichés sur " & $total & ". Filtrez par fournisseur pour préciser la liste.</p>")
  result.add("</section>")

proc renderProjectsRail() =
  let curPid = currentProjectId()
  put("project-name", html(if curPid.len > 0: curPid else: "…"))
  let arr = projectsModel{"projects"}.getElems
  if arr.len == 0:
    put("project-list", "<p class='fine'>Workflow unique actif</p>")
    return
  var items = ""
  for p in arr:
    let pid = p{"project_id"}.getStr
    let isAct = (pid == curPid)
    let cls = if isAct: "proj-item active" else: "proj-item"
    let ver = "v" & $p{"current_plan_version"}.getInt
    let lv = p{"last_verdict"}.getStr
    items.add("<button type='button' class='" & cls & "' data-action='select_project' data-project='" &
      html(pid) & "'><span>" & html(pid) & "</span><span class='proj-meta'>" &
      html(ver & (if lv.len > 0: " · " & lv else: "")) & "</span></button>")
  put("project-list", items)

proc render() =
  captureDraft()
  # The polling loop must not replace the textarea while the operator types.
  if view == ide and not busy and $activeId() in ["ide-content", "ide-filter", "ide-search"] and not skipDraftCapture: return
  if view == composer and not skipDraftCapture and (composerDragging() or
     ($activeId()).startsWith("composer-") or $activeId() == "workflow-draft"): return
  let step = selected()
  let pid = currentProjectId()
  renderProjectsRail()
  var modes = ""
  for m in ViewMode:
    let dis = (m == code and not hasIde(step))
    modes.add(button("mode", $m, "mode", active = (view == m), disabled = dis,
      extraAttrs = "data-mode='" & $m & "'"))
  put("modes", modes)

  var side = ""
  for s in model{"steps"}.getElems:
    let sid = s{"id"}.getStr
    let cls = if sid == selection: "active" else: ""
    side.add("<button type='button' class='" & cls & "' data-action='select' data-step='" &
      html(sid) & "'>" & html(sid) & "</button>")
  put("sidebar", side)

  let foot = if model{"aborted"}.getBool: "Abandonné"
    elif model{"pause_requested"}.getBool: "Pause demandée"
    elif model{"paused"}.getBool: "En pause"
    elif model{"capabilities","worker_active"}.getBool: "Exécution active"
    else: "Consultation en direct (" & pid & ")"
  put("session-foot", html(foot))

  var notice = ""
  if note.len > 0:
    notice = "<p class='verdict-alert'>" & html(note) & "</p>"

  let mainHtml = case view
    of providers:
      providersPanel()
    of newwf:
      statusStrip() & pendingHumanGatesPanel() & pendingConfirmationsPanel() &
        receiptPanel() & newProjectPanel() & parcoursPanel()
    of plan:
      statusStrip() & receiptPanel() & revisePanel() & planHistory() & parcoursPanel()
    of composer:
      notice & composerWorkbench()
    of ide:
      notice & ideWorkbench(step)
    of code:
      statusStrip() & editor(step) & parcoursPanel()
    of workflows:
      notice & statusStrip() & pendingHumanGatesPanel() & pendingConfirmationsPanel() &
        receiptPanel() & revisePanel() &
        "<div class='workbench'>" & graph() & inspector(step) & "</div>" &
        parcoursPanel()
  let graphX = if view == composer: composerScroll(cstring(pid), true) else: 0
  let graphY = if view == composer: composerScroll(cstring(pid), false) else: 0
  put("app", commandWatch() & mainHtml)
  if view == ide:
    wireIdeEditor(proc() =
      ideText = $fieldValue("ide-content")
      put("ide-highlight", highlightCode(ideText, ideFile{"path"}.getStr) & "\n"))
  if view == composer:
    restoreComposerScroll(graphX,graphY)
    wireComposerDrag(proc(id: cstring; x,y: int) =
      captureDraft()
      let draft = currentComposerDraft()
      if not busy and hasCmd("save_workflow_draft") and
         draftPlanVersion == model{"current_plan_version"}.getInt and
         draftRevision == model{"workflow_draft","draft_revision"}.getInt and
         moveComposerNode(draft, $id, x, y):
        workflowDraftText = $draft
      skipDraftCapture = true
      render())
  skipDraftCapture = false

proc loadIdeFiles(force = false) =
  if view != ide or currentProjectId().len == 0 or ideSaving or ideDirty(): return
  let pid = currentProjectId()
  let zone = ideZone
  let key = pid & ":" & zone & ":" & model{"workspace","candidate_hash"}.getStr
  if not force and ideListKey == key: return
  ideListKey = key
  inc ideGen
  let gen = ideGen
  ideState = "Lecture de l'arbre…"
  let req = newGet()
  proc finish() =
    if req.readyState != 4 or gen != ideGen or currentProjectId() != pid or ideZone != zone: return
    if req.status == 200:
      ideFilesModel = parseJson($req.responseText)
      ideState = "Arbre chargé"
    else:
      ideFilesModel = newJObject()
      ideState = "Arbre indisponible"
    render()
  req.onreadystatechange = finish
  req.open("GET", cstring("/api/ide/files?project_id=" & $uriPart(cstring(pid)) & "&zone=" & zone))
  req.send()

proc openIdeFile(path: string; line = 0) =
  captureDraft()
  if ideSaving or ideDirty():
    note = "Enregistrez ou abandonnez le brouillon avant de changer de fichier."
    render()
    return
  let pid = currentProjectId()
  let zone = ideZone
  let hash = ideFilesModel{"tree_hash"}.getStr
  inc ideGen
  let gen = ideGen
  ideState = "Ouverture…"
  let req = newGet()
  proc finish() =
    if req.readyState != 4 or gen != ideGen or currentProjectId() != pid or ideZone != zone: return
    if req.status == 200:
      ideFile = parseJson($req.responseText)
      ideText = editorText(ideFile{"text"}.getStr)
      if path notin ideTabs:
        if ideTabs.len >= 16: ideTabs.delete(0)
        ideTabs.add(path)
      skipDraftCapture = true
      ideState = "Fichier chargé"
    else:
      ideState = "Fichier inaccessible, binaire ou arbre obsolète"
    render()
    if line > 0 and req.status == 200 and view == ide: jumpToLine(line)
  req.onreadystatechange = finish
  req.open("GET", cstring("/api/ide/file?project_id=" & $uriPart(cstring(pid)) & "&zone=" & zone &
    "&path=" & $uriPart(cstring(path)) & "&tree=" & $uriPart(cstring(hash))))
  req.send()

proc searchIde() =
  captureDraft()
  let query = ideSearchQuery.strip()
  if query.len == 0: return
  let pid = currentProjectId()
  let zone = ideZone
  let hash = ideFilesModel{"tree_hash"}.getStr
  inc ideSearchGen
  let gen = ideSearchGen
  ideSearchState = "Recherche…"
  ideSearchModel = newJObject()
  render()
  let req = newGet()
  proc finish() =
    if req.readyState != 4 or gen != ideSearchGen or currentProjectId() != pid or ideZone != zone: return
    if req.status == 200:
      ideSearchModel = parseJson($req.responseText)
      ideSearchState = $ideSearchModel{"matches"}.getElems.len & " résultats"
    else: ideSearchState = "Recherche refusée ou arbre obsolète"
    render()
  req.onreadystatechange = finish
  req.open("GET", cstring("/api/ide/search?project_id=" & $uriPart(cstring(pid)) & "&zone=" & zone &
    "&q=" & $uriPart(cstring(query)) & "&tree=" & $uriPart(cstring(hash))))
  req.send()

proc finishIdeSave(body: JsonNode) =
  if not ideSaving: return
  ideSaving = false
  if body{"ok"}.getBool:
    resetIde()
    ideState = "Nouvelle révision enregistrée · inspection requise"
  else:
    ideState = body{"message"}.getStr("Enregistrement refusé")
  skipDraftCapture = true

proc loadSource() =
  let step = selected()
  if not step.hasTab(source): return
  let id = step{"id"}.getStr
  let tree = step{"accepted_tree_hash"}.getStr
  let pid = currentProjectId()
  let key = pid & ":" & id & ":" & tree
  if sourceCacheKey == key and sourceState in ["ready", "loading"]: return
  inc sourceGen
  let gen = sourceGen
  sourceCacheKey = key
  sourceState = "loading"
  let req = newGet()
  proc finish() =
    if req.readyState != 4: return
    if gen != sourceGen or sourceCacheKey != key or currentProjectId() != pid: return
    if req.status == 200:
      let node = parseJson($req.responseText)
      sourceBody = node{"text"}.getStr
      sourceState = "ready"
    else:
      sourceState = "unavailable"
    render()
  req.onreadystatechange = finish
  req.open("GET", cstring("/api/source?step=" & $uriPart(cstring(id)) &
    "&tree=" & $uriPart(cstring(tree)) & "&project_id=" & $uriPart(cstring(pid))))
  req.send()

proc applyFocus(focus: JsonNode) =
  ## One click = corresponding Studio state (projection-declared focus only).
  if focus.isNil or focus.kind != JObject: return
  let stepId = focus{"step_id"}.getStr
  if stepId.len > 0:
    selection = stepId
    resetSource()
  case focus{"view"}.getStr
  of "code": view = code
  of "plan": view = plan
  of "newwf": view = newwf
  else: view = workflows
  let rawTab = focus{"tab"}.getStr
  for t in CodeTab:
    if $t == rawTab: tab = t
  highlight = focus{"highlight"}.getStr
  render()
  if view == code: loadSource()

proc loadProviders() =
  if providerState == "loading": return
  providerState = "loading"
  let req = newGet()
  proc finish() =
    if req.readyState != 4: return
    providerState = "error"
    if req.status == 200:
      try:
        providerView = parseJson($req.responseText)
        providerState = "ready"
      except CatchableError: discard
    if view == providers: render()
  req.onreadystatechange = finish
  req.open("GET", "/api/providers")
  req.send()

proc fetchProjectsList() =
  if listing: return
  listing = true
  let req = newGet()
  proc finish() =
    if req.readyState != 4: return
    listing = false
    if req.status == 200:
      try:
        projectsModel = parseJson($req.responseText)
        render()
      except CatchableError:
        discard
  req.onreadystatechange = finish
  req.open("GET", cstring("/api/projects"))
  req.timeout = 60000
  req.send()

proc refresh() =
  # Coalesce timer ticks instead of discarding every slow snapshot.
  if refreshing: return
  if activeId() in [cstring("revise-input"), cstring("ask-objective"),
                    cstring("new-proj-id"), cstring("reassign-role"),
                    cstring("reassign-owner"), cstring("framing-answer"),
                    cstring("oracle-path"), cstring("workflow-draft"),
                    cstring("edit-path"), cstring("edit-content")]:
    return
  let pid = activeProjectId
  let url = if pid.len > 0: "/api/snapshot?project_id=" & $uriPart(cstring(pid)) else: "/api/snapshot"
  refreshing = true
  inc refreshGen
  let gen = refreshGen
  let expectedPid = pid
  let req = newGet()
  proc finish() =
    if req.readyState != 4: return
    ## Drop late responses after a newer refresh or project switch (M11 §5.1.4).
    if gen != refreshGen: return
    refreshing = false
    if req.status != 200:
      setConnection(false, "Hors ligne")
      return
    let snap = receiptBody(req.responseText)
    if not isPlainObject(snap):
      setConnection(false, "Instantané illisible")
      return
    let snapPid = snap{"project_id"}.getStr
    if expectedPid.len > 0 and snapPid.len > 0 and snapPid != expectedPid:
      return
    if activeProjectId.len > 0 and snapPid.len > 0 and snapPid != activeProjectId:
      return
    let schema = snap{"schema"}.getStr
    if schema.len > 0 and schema != StudioSchema:
      note = "Schéma inattendu: " & schema
    else:
      ## Absent schema on bootstrap / thin snapshots is tolerated; fill defaults.
      model = snap
      if not model.hasKey("schema"): model["schema"] = %StudioSchema
      if not model.hasKey("steps"): model["steps"] = newJArray()
      if not model.hasKey("events"): model["events"] = newJArray()
      if not model.hasKey("capabilities"):
        model["capabilities"] = %*{"commands": newJArray()}
      if activeProjectId.len == 0:
        activeProjectId = snap{"project_id"}.getStr
      var foundSel = false
      let nodes = graphNodes()
      for s in nodes:
        if s{"id"}.getStr == selection:
          foundSel = true
          break
      if not foundSel and nodes.len > 0:
        selection = nodes[0]{"id"}.getStr
      note = ""
    setConnection(true, "Connecté · " & currentProjectId())
    render()
    if view == code: loadSource()
    if view == ide: loadIdeFiles()
  req.onreadystatechange = finish
  req.open("GET", cstring(url))
  req.timeout = 60000
  req.send()
  fetchProjectsList()

proc forgetTracking(item: Pending) =
  let index = pending.find(item)
  if index < 0: return
  pending.delete(index)
  if not persistActiveCommand():
    storageError = "Impossible de mettre à jour le suivi de commande dans cet onglet."

proc finishTracked(item: Pending; parsed: JsonNode) =
  if item notin pending: return
  forgetTracking(item)
  if currentProjectId() == item.pid:
    let kind = item.kind
    lastReceipt = parsed
    if kind == "edit_candidate_file" and ideSaving: finishIdeSave(parsed)
    if kind == "save_workflow_draft" and parsed{"workflow_draft"} != nil:
      if parsed{"verdict"}.getStr in ["draft_saved", "draft_invalid"]:
        workflowDraftText = $parsed{"workflow_draft"}
        draftRevision = parsed{"workflow_draft","draft_revision"}.getInt
        draftHash = parsed{"workflow_draft","draft_hash"}.getStr
        draftPlanVersion = parsed{"workflow_draft","base_plan_version"}.getInt
        composerBaseline = workflowDraftText
        selectComposerNode(currentComposerDraft(), composerSelected)
        composerNotice = parsed{"message"}.getStr
        skipDraftCapture = true
    if kind == "edit_candidate_file" and parsed{"ok"}.getBool:
      editPathDraft = ""
      editContentDraft = ""
      editPlanVersion = -1
      editBaseHash = ""
      editBaseRef = ""
      skipDraftCapture = true
    # Discard an older snapshot that may still describe the previous state.
    inc refreshGen
    refreshing = false
    render()
    refresh()

proc validFor(item: Pending; body: JsonNode): bool =
  body{"command_id"}.getStr == item.cid and body{"project_id"}.getStr == item.pid and
    (item.kind.len == 0 or body{"command"}.getStr == item.kind)

proc uncertainResult(item: Pending) =
  item.uncertain = true
  item.message = "Issue inconnue · recherche du reçu sans relance"
  render()

proc pollOne(item: Pending) =
  if item.polling or item notin pending: return
  item.polling = true
  let req = newGet()
  proc finish() =
    if req.readyState != 4 or item notin pending: return
    item.polling = false
    var body: JsonNode
    if req.status == 200:
      body = receiptBody(req.responseText)
    if not item.validFor(body):
      uncertainResult(item)
    elif body{"status"}.getStr == "done" and body{"ok"} != nil and body["ok"].kind == JBool:
      finishTracked(item, body)
    elif body{"status"}.getStr == "active" and body{"worker_tracked"}.getBool:
      item.uncertain = false
      item.message = "Exécution en cours"
      render()
    else:
      uncertainResult(item)
  req.onreadystatechange = finish
  req.open("GET", cstring("/api/command?id=" & $uriPart(cstring(item.cid)) &
    "&project_id=" & $uriPart(cstring(item.pid))))
  req.timeout = 10000
  req.send()

proc pollCommandReceipt() =
  for item in pending: pollOne(item)

proc postCommand(kind: string; extra: JsonNode = nil; targetPid: string = "";
                 thenAskPlan = false) =
  let pid = if targetPid.len > 0: targetPid else: currentProjectId()
  if pid.len == 0 or pendingFor(pid, kind.isIntervention): return
  if kind != "create_project" and model{"project_id"}.getStr != pid: return
  captureDraft()
  let cid = $mintCommandId(cstring(kind))
  var env = %*{
    "schema": CommandSchema,
    "command_id": cid,
    "kind": kind,
    "project_id": pid,
    "payload": (if extra.isNil: newJObject() else: extra)
  }
  if kind in ["revise_plan", "pause_after_step", "run", "resume",
              "save_workflow_draft", "publish_workflow_draft",
              "edit_candidate_file", "restore_delivery", "reconcile_delivery"] and
     model{"current_plan_version"}.getInt >= 0:
    env["expected_plan_version"] = %model{"current_plan_version"}.getInt
    if kind in ["save_workflow_draft", "publish_workflow_draft"]:
      env["expected_plan_version"] = %draftPlanVersion
    elif kind == "edit_candidate_file":
      env["expected_plan_version"] = %editPlanVersion
  elif kind in ["create_project", "ask_plan"]:
    env["expected_plan_version"] = %0
  let item = Pending(pid:pid, cid:cid, kind:kind, message:"Envoi de la commande…")
  pending.add(item)
  if not persistActiveCommand():
    pending.delete(pending.high)
    storageError = "Commande non envoyée. Le navigateur n’a pas pu mémoriser son identifiant."
    if ideSaving: ideSaving = false
    render()
    return
  note = ""
  storageError = ""
  render()
  let req = newGet()
  proc finish() =
    if req.readyState != 4 or item notin pending: return
    let parsed = receiptBody(req.responseText)
    if req.status == 202 and item.validFor(parsed):
      item.message = "Commande prise en charge"
      render()
      pollOne(item)
    elif (req.status == 200 or req.status in 400..499 or
          (req.status == 503 and parsed{"verdict"}.getStr == "studio_busy")) and
         item.validFor(parsed) and parsed{"ok"} != nil and parsed["ok"].kind == JBool:
      finishTracked(item, parsed)
    elif req.status in 400..499 and parsed{"verdict"}.getStr in ["invalid", "unsupported_command"] and
         parsed{"command_id"} == nil:
      finishTracked(item, parsed)
    else:
      # Timeout, disconnect, 5xx or foreign response: GET only, even after 404.
      uncertainResult(item)
      pollOne(item)
  req.onreadystatechange = finish
  req.open("POST", cstring("/api/command"))
  req.timeout = 15000
  req.setRequestHeader("Content-Type", "application/json")
  req.setRequestHeader("Prefer", "respond-async")
  req.sendBody(cstring($env))

proc handleAction(target: Element) =
  let act = $target.getAttribute("data-action")
  case act
  of "mode":
    captureDraft()
    let rawMode = $target.getAttribute("data-mode")
    for m in ViewMode:
      if $m == rawMode: view = m
    skipDraftCapture = true
    render()
    if view == code: loadSource()
    if view == ide: loadIdeFiles()
    if view == providers: loadProviders()
  of "providers_reload":
    loadProviders()
  of "provider_filter":
    providerFilter = $target.getAttribute("data-provider")
    render()
  of "composer_expert", "composer_select", "composer_add", "composer_out", "composer_in",
     "composer_cancel_link", "composer_unlink", "composer_remove", "composer_apply",
     "composer_discard_form", "composer_autolayout", "composer_import", "composer_nudge", "composer_rebase":
    captureDraft()
    let draft = currentComposerDraft()
    let locked = busy or not hasCmd("save_workflow_draft") or
      draftPlanVersion != model{"current_plan_version"}.getInt or
      draftRevision != model{"workflow_draft","draft_revision"}.getInt
    composerNotice = ""
    if act == "composer_expert":
      if composerFormDirty(): composerNotice = "Appliquez ou annulez les paramètres avant de changer de vue."
      else:
        composerExpert = not composerExpert
        selectComposerNode(draft, "")
    elif act == "composer_discard_form": selectComposerNode(draft, composerSelected)
    elif composerFormDirty() and act notin ["composer_apply", "composer_cancel_link"]:
      composerNotice = "Appliquez ou annulez les paramètres avant de poursuivre."
    elif act == "composer_select": selectComposerNode(draft, $target.getAttribute("data-node"))
    elif act == "composer_cancel_link": composerFrom = ""
    elif act == "composer_rebase":
      if not busy and hasCmd("save_workflow_draft") and
         draftRevision == model{"workflow_draft","draft_revision"}.getInt and draft != nil and draft.kind == JObject:
        draftPlanVersion = model{"current_plan_version"}.getInt
        draft["base_plan_version"] = %draftPlanVersion
        workflowDraftText = $draft
        composerNotice = "Brouillon rebasé localement : enregistrez pour revalider."
    elif not locked and visualDraftError(draft).len == 0:
      var changed = false
      case act
      of "composer_add":
        let id = addComposerNode(draft, $target.getAttribute("data-kind"))
        changed = id.len > 0
        if changed: selectComposerNode(draft,id)
      of "composer_out": composerFrom = $target.getAttribute("data-node")
      of "composer_in":
        changed = setComposerEdge(draft, composerFrom, $target.getAttribute("data-node"), true)
        composerFrom = ""
      of "composer_unlink": changed = setComposerEdge(draft, $target.getAttribute("data-from"), composerSelected, false)
      of "composer_remove":
        changed = removeComposerNode(draft, composerSelected)
        if changed:
          selectComposerNode(draft, "")
          composerFrom = ""
      of "composer_apply":
        try:
          changed = updateComposerNode(draft, composerSelected, composerTitle, composerGoal, parseJson(composerConfig))
        except CatchableError: discard
        if changed: selectComposerNode(draft, composerSelected)
        else: composerNotice = "Paramètres JSON invalides, titre ou mandat manquant."
      of "composer_autolayout":
        draft["composer_layout"] = newJObject()
        changed = true
      of "composer_nudge":
        for pos in composerLayout(draft):
          if pos.id != composerSelected: continue
          let direction = $target.getAttribute("data-dir")
          let dx = if direction == "left": -24 elif direction == "right": 24 else: 0
          let dy = if direction == "up": -24 elif direction == "down": 24 else: 0
          changed = moveComposerNode(draft,pos.id,pos.x+dx,pos.y+dy)
      of "composer_import":
        if composerNodes(draft).len == 0:
          let recipe = model{"typed_recipe"}
          if recipe != nil and recipe.kind == JObject:
            let imported = recipe.copy()
            imported["schema"] = %"nimfactory.workflow-draft/0.1"
            imported["base_plan_version"] = %draftPlanVersion
            imported["composer_layout"] = newJObject()
            if visualDraftError(imported).len == 0:
              workflowDraftText = $imported
              selectComposerNode(imported,"")
      else: discard
      if changed: workflowDraftText = $draft
    skipDraftCapture = true
    render()
  of "ide_zone":
    captureDraft()
    if ideSaving or ideDirty():
      note = "Enregistrez ou abandonnez le brouillon avant de changer d’arbre."
      render()
      return
    resetIde()
    ideZone = $target.getAttribute("data-zone")
    render()
    loadIdeFiles(true)
  of "ide_reload":
    captureDraft()
    if not ideDirty(): loadIdeFiles(true)
  of "ide_filter":
    captureDraft()
    render()
  of "ide_open": openIdeFile($target.getAttribute("data-path"))
  of "ide_close":
    captureDraft()
    let path = $target.getAttribute("data-path")
    if ideSaving or (path == ideFile{"path"}.getStr and ideDirty()):
      note = "Le brouillon doit être enregistré ou abandonné avant fermeture."
      render()
      return
    let idx = ideTabs.find(path)
    if idx >= 0: ideTabs.delete(idx)
    if path == ideFile{"path"}.getStr:
      inc ideGen
      ideFile = newJObject()
      ideText = ""
      skipDraftCapture = true
    render()
  of "ide_search": searchIde()
  of "ide_hit":
    if ideZone == "candidate" and ideSearchModel{"tree_hash"}.getStr != model{"workspace","candidate_hash"}.getStr:
      ideSearchState = "Résultats obsolètes · relancez la recherche"
      render()
      return
    let line = ($target.getAttribute("data-line")).parseInt
    openIdeFile($target.getAttribute("data-path"), line)
  of "ide_panel":
    idePanel = $target.getAttribute("data-panel")
    render()
  of "ide_discard":
    ideText = editorText(ideFile{"text"}.getStr)
    skipDraftCapture = true
    render()
  of "ide_save":
    captureDraft()
    if busy or not ideDirty() or not hasCmd("edit_candidate_file") or ideZone != "candidate" or
       ideFile{"path"}.getStr.len == 0 or ideFile{"tree_hash"}.getStr != model{"workspace","candidate_hash"}.getStr or
       ideFile{"plan_version"}.getInt != model{"current_plan_version"}.getInt: return
    editBaseHash = ideFile{"tree_hash"}.getStr
    editBaseRef = ideFile{"candidate_ref"}.getStr
    editPlanVersion = ideFile{"plan_version"}.getInt
    ideSaving = true
    postCommand("edit_candidate_file", %*{"path": ideFile{"path"}.getStr, "content": ideSavedText(),
      "base_tree_hash": editBaseHash, "candidate_tree_ref": editBaseRef})
  of "tab":
    let rawTab = $target.getAttribute("data-tab")
    for t in CodeTab:
      if $t == rawTab: tab = t
    render()
    if tab == source: loadSource()
  of "select":
    selection = $target.getAttribute("data-step")
    resetSource()
    render()
    if view == code: loadSource()
  of "select_project":
    captureDraft()
    if ideDirty() or composerDirty():
      note = "Enregistrez ou abandonnez le brouillon avant de changer de projet."
      render()
      return
    let pid = $target.getAttribute("data-project")
    if pid != currentProjectId():
      resetProjectContext(pid)
      render()
      refresh()
  of "detach_command":
    let cid = $target.getAttribute("data-command-id")
    for item in pending:
      if item.cid == cid and item.pid == currentProjectId() and item.uncertain:
        if confirmAction(cstring("Arrêter le suivi de " & cid & " ? La commande peut encore agir. Vérifiez le journal avant toute nouvelle tentative.")):
          forgetTracking(item)
          if item.kind == "edit_candidate_file": ideSaving = false
          render()
        return
  of "restore_delivery", "reconcile_delivery":
    let eid = model{"delivery_effect","effect_id"}.getStr
    if not hasCmd(act) or eid.len == 0 or busy: return
    let prompt = if act == "restore_delivery": "Restaurer les fichiers de cette opération depuis la sauvegarde ?"
                 else: "Réconcilier le journal avec le commit ou l’état initial vérifié ?"
    if confirmAction(cstring(prompt & "\n" & currentProjectId() & " · " & eid)):
      postCommand(act, %*{"expected_effect_id":eid})
  of "run": postCommand("run")
  of "pause_after_step": postCommand("pause_after_step", %*{"pause_after_step": true, "max_steps": 1})
  of "pause": postCommand("pause")
  of "resume": postCommand("resume", %*{"execute": true})
  of "abort": postCommand("abort", %*{"reason": "Opérateur Studio"})
  of "publish_revision": postCommand("publish_revision")
  of "reload_workflow_draft":
    if busy: return
    resetComposer()
    workflowDraftText = ""
    draftRevision = -1
    draftHash = ""
    skipDraftCapture = true
    render()
  of "save_workflow_draft":
    captureDraft()
    if composerFormDirty():
      composerNotice = "Appliquez ou annulez les paramètres avant de valider."
      skipDraftCapture = true
      render()
      return
    var draftNode: JsonNode
    try:
      draftNode = parseJson(workflowDraftText)
    except CatchableError:
      note = "Brouillon JSON invalide"
      render()
      return
    if draftNode.kind != JObject: return
    draftNode["expected_draft_revision"] = %draftRevision
    draftNode["base_plan_version"] = %draftPlanVersion
    postCommand("save_workflow_draft", %*{"workflow_draft": draftNode})
  of "publish_workflow_draft":
    captureDraft()
    if composerDirty():
      composerNotice = "Enregistrez les modifications avant publication."
      skipDraftCapture = true
      render()
      return
    try:
      let draft = parseJson(workflowDraftText)
      if draft.kind != JObject: return
      draft["expected_draft_revision"] = %draftRevision
      draft["expected_draft_hash"] = %draftHash
      postCommand("publish_workflow_draft", %*{"workflow_draft": draft})
    except CatchableError:
      note = "Brouillon JSON invalide"
      render()
  of "edit_candidate_file":
    captureDraft()
    if editPathDraft.strip().len == 0:
      note = "Chemin relatif requis pour l’édition candidat"
      render()
      return
    let baseHash = editBaseHash
    postCommand("edit_candidate_file", %*{
      "path": editPathDraft.strip(),
      "content": editContentDraft,
      "base_tree_hash": baseHash,
      "expected_plan_version": editPlanVersion,
      "candidate_tree_ref": editBaseRef
    })
  of "inspect_candidate": postCommand("inspect_candidate")
  of "preview_candidate":
    captureDraft()
    let oracle = oraclePathDraft.strip()
    if oracle.len == 0:
      note = "Chemin oracle requis pour prévisualiser (pas de champ partagé)"
      render()
      return
    postCommand("preview_candidate", %*{"oracle_path": oracle})
  of "accept_candidate": postCommand("accept_candidate")
  of "deliver_local":
    if not hasCmd("deliver_local"):
      note = "Livraison locale indisponible (sceau candidat insuffisant)"
      render()
      return
    postCommand("deliver_local")
  of "rollback_local": postCommand("rollback_local")
  of "attach_typed_recipe":
    captureDraft()
    ## Path provided via refine draft when attaching from Studio (explicit payload).
    if refinementDraft.strip().len == 0:
      note = "Chemin de recette typée requis"
      render()
      return
    postCommand("attach_typed_recipe", %*{
      "typed_recipe_path": refinementDraft.strip()
    })
  of "clarify_framing":
    captureDraft()
    let answer = framingAnswerDraft.strip()
    if answer.len == 0:
      ## Never invent a pilot answer (no silent default).
      note = "Réponse de cadrage obligatoire"
      render()
      return
    var answers = newJArray()
    let fq = model{"framing_questions"}.getElems
    if fq.len > 0:
      answers.add(%*{
        "question": fq[0].getStr,
        "answer": answer
      })
    else:
      note = "Aucune question de cadrage"
      render()
      return
    postCommand("clarify_framing", %*{"clarify_answers": answers})
  of "ask":
    captureDraft()
    var obj = objectiveDraft.strip()
    if obj.len == 0:
      obj = model{"pending_intent","objective"}.getStr
    if obj.len == 0:
      obj = model{"objective"}.getStr
    postCommand("ask_plan", %*{"objective": obj})
  of "create_workflow":
    captureDraft()
    let pid = if newProjIdDraft.strip().len > 0: newProjIdDraft.strip() else: "wf-" & $mintCommandId("p")
    let obj = if objectiveDraft.strip().len > 0: objectiveDraft.strip() else: "Nouveau workflow"
    if busy: return
    if ideDirty() or composerDirty():
      note = "Enregistrez ou abandonnez le brouillon avant de créer un projet."
      render()
      return
    resetProjectContext(pid)
    render()
    ## Create only — durable pending_intent (next_action=ask) surfaces resume CTA.
    ## Optional one-click chain remains available via thenAskPlan=false + ask button.
    postCommand("create_project", %*{"objective": obj}, targetPid = pid, thenAskPlan = false)
  of "revise":
    captureDraft()
    postCommand("revise_plan", %*{"refinement": refinementDraft})
  of "reassign_step":
    captureDraft()
    postCommand("reassign_step", %*{
      "step_id": selection,
      "role": reassignRoleDraft,
      "assigned_to": reassignOwnerDraft
    })
  of "confirm_approve", "confirm_deny":
    let cid = $target.getAttribute("data-confirm-id")
    let stId = $target.getAttribute("data-step-id")
    let toolNm = $target.getAttribute("data-tool-name")
    postCommand("confirm_response", %*{
      "confirm_id": cid,
      "step_id": stId,
      "tool_name": toolNm,
      "approved": (act == "confirm_approve"),
      "reason": (if act == "confirm_approve": "Approuvé dans Studio" else: "Refusé dans Studio")
    })
  of "human_approve", "human_reject":
    let stId = $target.getAttribute("data-step-id")
    let approved = act == "human_approve"
    postCommand(
      (if approved: "approve_step" else: "reject_step"),
      %*{
        "step_id": stId,
        "reason": (if approved: "Approuvé dans Studio" else: "Rejeté dans Studio")
      })
  of "journal_toggle":
    showAllEvents = not showAllEvents
    render()
  of "parcours_stage":
    let stageId = $target.getAttribute("data-stage")
    var focus = newJNull()
    for st in model{"parcours","stages"}.getElems:
      if st{"id"}.getStr == stageId:
        focus = st{"focus"}
        break
    if focus.kind == JObject:
      applyFocus(focus)
    else:
      highlight = stageId
      render()
  of "parcours_event":
    let seqNo = $target.getAttribute("data-seq")
    var focus = newJNull()
    for it in model{"parcours","items"}.getElems:
      if $it{"seq"}.getBiggestInt == seqNo:
        focus = it{"focus"}
        break
    if focus.kind != JObject:
      let stepId = $target.getAttribute("data-step")
      let stage = $target.getAttribute("data-stage")
      focus = %*{
        "view": (if stage == "diff" or stage == "resultat": "code" else: "workflows"),
        "tab": (if stage == "diff": "Diff" elif stage == "resultat": "Reçu" else: ""),
        "step_id": stepId,
        "highlight": stage
      }
    applyFocus(focus)
  else:
    discard

document.addEventListener("click", proc(ev: Event) =
  let t = actionTarget(ev.target)
  if t != nil:
    handleAction(t)
)

window.addEventListener("load", proc(ev: Event) =
  studioTheme = $storedTheme()
  if studioTheme notin ["moss", "forge", "slate", "sand"]: studioTheme = "moss"
  applyTheme(cstring(studioTheme))
  let picker = document.getElementById("theme-picker")
  if picker != nil:
    picker.addEventListener("change", proc(ev: Event) =
      let chosen = $fieldValue("theme-picker")
      if chosen in ["moss", "forge", "slate", "sand"]:
        studioTheme = chosen
        applyTheme(cstring(chosen)))
  restoreActiveCommand()
  refresh()
  pollCommandReceipt()
  discard window.setInterval(proc() =
    refresh()
    pollCommandReceipt()
  , 1500)
)
