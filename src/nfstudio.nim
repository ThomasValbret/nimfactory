import std/[json, os, osproc, strutils, sysrand, sets, tables]
import nf2/[contracts,store,gtk,drafts]

type View = object
  window, chooser, project, budget, prompt, status, editor, filePath, timeline, graph, workflow, notebook,
    buildButton, amendButton, importPath, exportPath, edgeTarget, edgeSource: Widget
  store: Store
  child: Process
  root, binary, version, currentFile, initialRun: string
  draft: Draft
  selectionEpoch: int
  pending: Pending
  choices: seq[string]
  plan: JsonNode
  completed: HashSet[string]
  loop: pointer
  smoke, smokeOk, syncing: bool
  planLoaded: bool

var ui: View
proc entryText(w: Widget): string = $gtk_editable_get_text(w)
proc status(msg: string) = gtk_label_set_text(ui.status,msg.cstring)
proc report(fn: proc()) =
  try: fn()
  except CatchableError as err: status(err.msg)

proc labelButton(box: Widget; name: string; handler: pointer): Widget =
  result = gtk_button_new_with_label(name.cstring)
  discard g_signal_connect_data(result,"clicked",handler,nil,nil,0)
  gtk_box_append(box,result)

proc newId(): string =
  for b in urandom(8): result.add toHex(b).toLowerAscii()

proc picked(): string = $gtk_combo_box_get_active_id(ui.chooser)

proc choice(who: Owner): string =
  if who.run.len > 0: who.run
  elif who.project.len > 0: "new:" & who.project
  else: ""

proc setEntry(w: Widget; value: string) =
  gtk_editable_set_enable_undo(w,0)
  gtk_editable_set_text(w,value.cstring)
  gtk_editable_set_enable_undo(w,1)

proc replaceText(w: Widget; value: string) =
  let buffer = gtk_text_view_get_buffer(w)
  gtk_text_buffer_set_enable_undo(buffer,0)
  w.setText(value)
  gtk_text_buffer_set_enable_undo(buffer,1)

proc showFile(path, code: string) =
  ui.currentFile = path
  ui.editor.replaceText(code)
  let language = if path.len == 0: nil else:
    gtk_source_language_manager_guess_language(gtk_source_language_manager_get_default(),path.cstring,nil)
  gtk_source_buffer_set_language(gtk_text_view_get_buffer(ui.editor),language)

proc capture(): Editor =
  Editor(prompt:ui.prompt.text, workflow:ui.workflow.text, code:ui.editor.text,
    filePath:ui.filePath.entryText, currentFile:ui.currentFile,
    importPath:ui.importPath.entryText, exportPath:ui.exportPath.entryText,
    edgeSource:ui.edgeSource.entryText, edgeTarget:ui.edgeTarget.entryText,
    budget:ui.budget.entryText, planLoaded:ui.planLoaded, edits:ui.draft.body.edits)

proc preserve() =
  if ui.draft.id.len > 0: ui.store.persist(ui.draft,capture())

proc enableEditing(enabled: bool) =
  for w in [ui.prompt,ui.workflow,ui.editor,ui.filePath,ui.importPath,ui.exportPath,
            ui.budget,ui.edgeSource,ui.edgeTarget]:
    gtk_widget_set_sensitive(w,cint(enabled))

proc activate(who: Owner) =
  if ui.draft.owner == who: return
  preserve() # A failed save must leave the active editor intact.
  let next = ui.store.loadDraft(who)
  let body = next.body
  inc ui.selectionEpoch
  ui.draft = next
  enableEditing(true)
  ui.version = ""
  ui.planLoaded = body.planLoaded
  ui.plan = nil
  ui.completed.clear()
  ui.timeline.setText("")
  ui.project.setEntry(who.project)
  ui.prompt.replaceText(body.prompt)
  ui.budget.setEntry(body.budget)
  ui.workflow.replaceText(body.workflow)
  ui.edgeSource.setEntry(body.edgeSource)
  ui.edgeTarget.setEntry(body.edgeTarget)
  ui.filePath.setEntry(body.filePath)
  showFile(body.currentFile,body.code)
  ui.importPath.setEntry(body.importPath)
  ui.exportPath.setEntry(body.exportPath)
  gtk_widget_queue_draw(ui.graph)
  status(who.project & " · brouillon")

proc checked(mission = true): Owner =
  result = ui.draft.owner
  let id = picked()
  if result.run.len == 0: require(id == result.choice, Provenance)
  result.checkSelection(ui.root,ui.project.entryText.strip,if id.startsWith("new:"): "" else: id)
  if mission: require(result.run.len > 0,"Choisissez une mission")
  discard ui.store.owner(result.project,result.run)

proc selectCurrent() =
  if ui.draft.owner.run.len == 0: return
  let r = ui.store.inspect(ui.draft.owner.run)
  let evidence = r["events"]
  let rev = if evidence.len > 0: $evidence[^1]["seq"] else: "0"
  if ui.version == ui.draft.owner.run & ":" & rev: return
  ui.version = ui.draft.owner.run & ":" & rev
  ui.plan = r.getOrDefault("plan")
  if not ui.planLoaded and ui.plan != nil and ui.workflow.text.len == 0:
    ui.workflow.replaceText(pretty(ui.plan))
    ui.planLoaded = true
  if ui.workflow.text.len > 0:
    try:
      let edited = parseJson(ui.workflow.text)
      discard decodePlan(edited,"auto")
      ui.plan = edited
    except CatchableError: discard # Keep the text, even when incomplete.
  ui.completed.clear()
  var lines: seq[string]
  var last = ""
  var spent = 0'i64
  var pending = 0'i64
  for u in r["usage"]:
    spent += parseBiggestInt(u["spentMicroUsd"].getStr())
    if u["status"].getStr() == "unknown": pending += parseBiggestInt(u["reserveMicroUsd"].getStr())
  for e in evidence:
    let k = e["kind"].getStr()
    if k == "work_written": ui.completed.incl e["data"]["work"].getStr()
    lines.add $e["seq"] & "  " & k & "\n" & pretty(e["data"],2)
    if e["data"].kind == JObject and e["data"].hasKey("message"): last = e["data"]["message"].getStr()
  ui.timeline.setText(lines.join("\n\n"))
  let project = r["project"].getStr()
  status(project & " · " & r["status"].getStr() & " · " & $spent & " µUSD consommés · " &
    $pending & " µUSD réservés" & (if last.len > 0: "\n" & last else: ""))
  let count = if ui.plan != nil and ui.plan.hasKey("work"): ui.plan["work"].len else: 0
  gtk_drawing_area_set_content_height(ui.graph,cint max(210, count * 78 + 48))
  gtk_widget_queue_draw(ui.graph)

proc choose(id: string) =
  ui.syncing = true
  defer: ui.syncing = false
  discard gtk_combo_box_set_active_id(ui.chooser,id.cstring)

proc refresh() =
  let rows = ui.store.rows("""SELECT id,project FROM runs ORDER BY rowid DESC LIMIT 200""")
  var ids, labels: seq[string]
  for row in rows:
    ids.add row[0]
    labels.add row[1] & " · " & row[0][0..7]
  for row in ui.store.rows("SELECT project FROM studio_drafts_v1 WHERE run='' ORDER BY project"):
    ids.add "new:" & row[0]
    labels.add row[0] & " · création"
  if ui.draft.id.len == 0:
    if ui.initialRun.len > 0:
      activate(ui.store.owner(ui.store.runRow(ui.initialRun)[0],ui.initialRun))
    elif rows.len > 0:
      activate(ui.store.owner(rows[0][1],rows[0][0]))
    elif ids.len > 0:
      activate(ui.store.owner(ids[0][4..^1],""))
  if ui.pending.follow(ui.draft.owner,ui.selectionEpoch):
    let target = ui.store.rows("SELECT id FROM runs WHERE project=? AND command=?",
                               ui.pending.origin.project, ui.pending.command)
    if target.len == 1:
      activate(ui.store.owner(ui.pending.origin.project,target[0][0]))
      ui.pending.command = ""
  let selected = ui.draft.owner.choice
  if selected.len > 0 and selected notin ids:
    ids.add selected
    labels.add ui.draft.owner.project & " · " & selected
  if ui.choices != ids:
    ui.syncing = true
    try:
      gtk_combo_box_text_remove_all(ui.chooser)
      for i,id in ids: gtk_combo_box_text_append(ui.chooser,id.cstring,labels[i].cstring)
      ui.choices = ids
    finally: ui.syncing = false
  if picked() != selected: choose(selected)
  selectCurrent()

proc graphical(area: Widget; cr: pointer; width,height: cint; data: pointer) {.cdecl.} =
  if ui.plan == nil or not ui.plan.hasKey("work"): return
  let works = ui.plan["work"]
  cairo_set_font_size(cr,14)
  var y = initTable[string,float]()
  for idx in 0..<works.len:
    y[works[idx]["name"].getStr()] = 42.0 + idx.float * 76.0
  let w = min(420.0,max(150.0,width.float-114.0))
  cairo_set_line_width(cr,1.6)
  cairo_set_source_rgb(cr,0.22,0.45,0.48)
  for item in works:
    let row = y[item["name"].getStr()]
    for dep in item["dependencies"]:
      if y.hasKey(dep.getStr()):
        let origin = y[dep.getStr()]
        cairo_move_to(cr,68,origin+14)
        cairo_line_to(cr,40,origin+14)
        cairo_line_to(cr,40,row+14)
        cairo_line_to(cr,68,row+14)
        cairo_stroke(cr)
  for item in works:
    let name = item["name"].getStr()
    let row = y[name]
    if name in ui.completed: cairo_set_source_rgb(cr,0.74,0.88,0.81)
    else: cairo_set_source_rgb(cr,0.86,0.89,0.92)
    cairo_rectangle(cr,68,row-8,w,52)
    cairo_fill(cr)
    cairo_set_source_rgb(cr,0.09,0.18,0.22)
    cairo_move_to(cr,80,row+12)
    cairo_show_text(cr,name.cstring)
    cairo_move_to(cr,80,row+31)
    cairo_show_text(cr,(if name in ui.completed: "Candidat produit" else: "En attente ou en cours").cstring)

proc launch(args: seq[string]; command = "") =
  require(ui.child == nil,"Travail déjà lancé par cette fenêtre")
  ui.child = startProcess(ui.binary,args=args,options={poParentStreams})
  ui.pending = Pending(origin:ui.draft.owner, epoch:ui.selectionEpoch, command:command)
  gtk_widget_set_sensitive(ui.buildButton,0)
  gtk_widget_set_sensitive(ui.amendButton,0)

proc start(amend: bool; useWorkflow = false) =
  let who = checked(amend)
  require(ui.child == nil,"Travail déjà lancé par cette fenêtre")
  require(ui.prompt.text.strip.len > 0,"Saisissez une demande")
  ui.store.checkBase(who,ui.store.latest(who.project))
  let budget = parseBiggestInt(ui.budget.entryText)
  require(budget >= 0,"Budget positif ou nul attendu")
  if useWorkflow: discard decodePlan(parseJson(ui.workflow.text),"auto")
  let path = ui.importPath.entryText.strip
  if path != ui.draft.draftPath: externalPath(path)
  preserve()
  let command = newId()
  var args = @[if amend: "amend" else: "build","--root:" & ui.root,
    "--command:" & command,"--budget:" & $budget,"--project:" & who.project,
    "--draft:" & ui.draft.id,"--revision:" & $ui.draft.revision]
  if who.run.len > 0: args.add "--run:" & who.run
  if useWorkflow: args.add "--draft-plan:yes"
  launch(args,command)
  status("Mission envoyée")

proc submit(w: Widget; data: pointer) {.cdecl.} = report(proc() = start(false))
proc amend(w: Widget; data: pointer) {.cdecl.} = report(proc() = start(true))
proc useWorkflow(w: Widget; data: pointer) {.cdecl.} = report(proc() = start(false,true))
proc selection(w: Widget; data: pointer) {.cdecl.} =
  if ui.syncing: return
  report(proc() =
    let id = picked()
    try:
      if id.startsWith("new:"): activate(ui.store.owner(id[4..^1],""))
      else: activate(ui.store.owner(ui.store.runRow(id)[0],id))
      selectCurrent()
    except CatchableError:
      choose(ui.draft.owner.choice)
      raise)

proc newProject(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    let name = ui.project.entryText.strip
    let who = ui.store.owner(name,"")
    require(ui.store.latest(name).len == 0,"Ce projet existe. Choisissez sa version.")
    activate(who)
    ui.project.setEntry(name)
    preserve()
    refresh())

proc stop(action: string) =
  let who = checked()
  ui.store.stop(who.run,action)
  status(who.project & " · " & action)

proc pause(w: Widget; data: pointer) {.cdecl.} = report(proc() = stop("pause"))
proc cancel(w: Widget; data: pointer) {.cdecl.} = report(proc() = stop("cancel"))
proc resumeClicked(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    let who = checked()
    launch(@["resume","--root:" & ui.root,"--project:" & who.project,"--run:" & who.run])
    status("Reprise demandée"))

proc exportClicked(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    let who = checked()
    let dest = ui.exportPath.entryText.strip
    require(dest.len > 0,"Saisissez le dossier de destination")
    externalPath(dest)
    launch(@["export","--root:" & ui.root,"--project:" & who.project,
             "--run:" & who.run,"--dest:" & dest])
    status("Export demandé"))

proc changeEdge(remove: bool) =
  discard checked(false)
  let draft = parseJson(ui.workflow.text)
  let source = ui.edgeSource.entryText.strip
  let target = ui.edgeTarget.entryText.strip
  require(identifier(source) and identifier(target) and source != target,"Choisissez deux travaux distincts")
  var changed = false
  for work in draft["work"]:
    if work["name"].getStr() != target: continue
    var deps = newJArray()
    for dep in work["dependencies"]:
      if dep.getStr() != source: deps.add dep
    if not remove: deps.add %source
    work["dependencies"] = deps
    changed = true
  require(changed,"Travail destinataire absent")
  discard decodePlan(draft,"auto")
  ui.workflow.setText(pretty(draft))
  ui.plan = draft
  gtk_widget_queue_draw(ui.graph)
  status("Brouillon de workflow mis à jour")

proc addEdge(w: Widget; data: pointer) {.cdecl.} = report(proc() = changeEdge(false))
proc removeEdge(w: Widget; data: pointer) {.cdecl.} = report(proc() = changeEdge(true))

proc fileContent(who: Owner; path: string): string =
  require(pathValid(path),"Chemin non valide")
  for edit in ui.draft.body.edits:
    if edit.path == path: return edit.content
  let original = expandFilename(ui.root)/"runs"/who.run/"published"/"source"
  let file = original/path
  require(fileExists(file) and expandFilename(file) == file,"Fichier absent de cette livraison")
  readFile(file)

proc openFile(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    let who = checked()
    require(ui.store.runRow(who.run)[2] == "done","Choisissez une livraison")
    if ui.currentFile.len == 0:
      require(ui.editor.text.len == 0,"Copiez le texte avant d’ouvrir un fichier.")
    else:
      require(ui.editor.text == fileContent(who,ui.currentFile),"Enregistrez le fichier ouvert avant de le remplacer.")
    let path = ui.filePath.entryText
    showFile(path,fileContent(who,path))
    gtk_notebook_set_current_page(ui.notebook,0)
    status("Brouillon de " & path))

proc saveFile(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    discard checked()
    require(ui.currentFile.len > 0 and ui.currentFile == ui.filePath.entryText,
            "Ouvrez un fichier de cette livraison")
    var body = capture()
    var replaced = false
    for edit in body.edits.mitems:
      if edit.path == body.currentFile:
        edit.content = body.code
        replaced = true
    if not replaced: body.edits.add FileData(path:body.currentFile,content:body.code)
    body.importPath = ui.draft.draftPath
    ui.store.persist(ui.draft,body)
    ui.importPath.setEntry(body.importPath)
    status("Brouillon enregistré. Construire vérifie le nouveau candidat."))

proc tick(data: pointer): cint {.cdecl.} =
  report(proc() =
    if ui.child != nil:
      let code = ui.child.peekExitCode()
      if code >= 0:
        ui.child.close()
        ui.child = nil
        gtk_widget_set_sensitive(ui.buildButton,1)
        gtk_widget_set_sensitive(ui.amendButton,1)
        refresh()
        if ui.pending.origin == ui.draft.owner and ui.pending.epoch == ui.selectionEpoch:
          status(if code == 0: "Commande terminée" else: "Commande arrêtée · vérifier la provenance et les preuves")
        ui.pending = Pending()
    refresh())
  if ui.smoke and gtk_widget_get_mapped(ui.window) == 1:
    ui.smokeOk = true
    g_main_loop_quit(ui.loop)
  1
proc windowClose(w:Widget; data:pointer): cint {.cdecl.} =
  report(proc() =
    preserve()
    g_main_loop_quit(ui.loop))
  1

proc create() =
  ui.window = gtk_window_new()
  gtk_window_set_title(ui.window,"NimFactory Studio")
  gtk_window_set_default_size(ui.window,1160,780)
  let body = gtk_box_new(1,10)
  body.narrow(14)
  gtk_window_set_child(ui.window,body)
  let heading = label("NimFactory Studio")
  gtk_widget_add_css_class(heading,"title-1")
  gtk_box_append(body,heading)
  let bar = gtk_box_new(0,8)
  gtk_box_append(body,bar)
  ui.chooser = gtk_combo_box_text_new()
  discard g_signal_connect_data(ui.chooser,"changed",cast[pointer](selection),nil,nil,0)
  gtk_widget_set_hexpand(ui.chooser,1)
  gtk_box_append(bar,ui.chooser)
  discard labelButton(bar,"Nouveau",cast[pointer](newProject))
  discard labelButton(bar,"Pause",cast[pointer](pause))
  discard labelButton(bar,"Reprendre",cast[pointer](resumeClicked))
  discard labelButton(bar,"Annuler",cast[pointer](cancel))

  let paned = gtk_paned_new(0)
  gtk_widget_set_vexpand(paned,1)
  gtk_paned_set_position(paned,330)
  gtk_box_append(body,paned)
  let request = gtk_box_new(1,8)
  gtk_paned_set_start_child(paned,request)
  gtk_widget_set_size_request(request,260,-1)
  gtk_box_append(request,label("Demande"))
  ui.project = entry("Identifiant du projet")
  gtk_box_append(request,ui.project)
  ui.prompt = gtk_text_view_new()
  gtk_text_view_set_wrap_mode(ui.prompt,3)
  let scroll = gtk_scrolled_window_new()
  gtk_widget_set_vexpand(scroll,1)
  gtk_scrolled_window_set_child(scroll,ui.prompt)
  gtk_box_append(request,scroll)
  ui.importPath = entry("Dossier source à importer")
  gtk_box_append(request,ui.importPath)
  gtk_box_append(request,label("Budget de la demande en micro-USD"))
  ui.budget = entry("Micro-USD")
  gtk_editable_set_text(ui.budget,"1800000")
  gtk_box_append(request,ui.budget)
  ui.buildButton = labelButton(request,"Construire",cast[pointer](submit))
  ui.amendButton = labelButton(request,"Amender la mission",cast[pointer](amend))

  let side = gtk_box_new(1,8)
  side.narrow(8)
  gtk_paned_set_end_child(paned,side)
  let filebar = gtk_box_new(0,6)
  gtk_box_append(side,filebar)
  ui.filePath = entry("Chemin dans le projet")
  gtk_widget_set_hexpand(ui.filePath,1)
  gtk_box_append(filebar,ui.filePath)
  discard labelButton(filebar,"Ouvrir",cast[pointer](openFile))
  discard labelButton(filebar,"Enregistrer le brouillon",cast[pointer](saveFile))
  ui.notebook = gtk_notebook_new()
  gtk_widget_set_vexpand(ui.notebook,1)
  gtk_box_append(side,ui.notebook)
  ui.editor = gtk_source_view_new()
  gtk_text_view_set_monospace(ui.editor,1)
  gtk_source_view_set_show_line_numbers(ui.editor,1)
  gtk_source_view_set_auto_indent(ui.editor,1)
  gtk_source_view_set_highlight_current_line(ui.editor,1)
  ui.notebook.tab(ui.editor,"Code")
  ui.graph = gtk_drawing_area_new()
  gtk_drawing_area_set_draw_func(ui.graph,graphical,nil,nil)
  let flow = gtk_box_new(1,8)
  let edgebar = gtk_box_new(0,6)
  gtk_box_append(flow,edgebar)
  ui.edgeSource = entry("Travail prédécesseur")
  ui.edgeTarget = entry("Travail destinataire")
  gtk_widget_set_hexpand(ui.edgeSource,1)
  gtk_widget_set_hexpand(ui.edgeTarget,1)
  gtk_box_append(edgebar,ui.edgeSource)
  gtk_box_append(edgebar,ui.edgeTarget)
  discard labelButton(edgebar,"Ajouter le lien",cast[pointer](addEdge))
  discard labelButton(edgebar,"Retirer le lien",cast[pointer](removeEdge))
  gtk_box_append(flow,ui.graph)
  ui.notebook.tab(flow,"Workflow")
  ui.workflow = gtk_source_view_new()
  gtk_text_view_set_monospace(ui.workflow,1)
  gtk_source_view_set_show_line_numbers(ui.workflow,1)
  ui.notebook.tab(ui.workflow,"Plan éditable")
  discard labelButton(filebar,"Exécuter le plan",cast[pointer](useWorkflow))
  ui.timeline = gtk_text_view_new()
  gtk_text_view_set_editable(ui.timeline,0)
  gtk_text_view_set_monospace(ui.timeline,1)
  gtk_text_view_set_wrap_mode(ui.timeline,3)
  ui.notebook.tab(ui.timeline,"Reçus et diagnostics")

  let output = gtk_box_new(0,8)
  gtk_box_append(side,output)
  ui.exportPath = entry("Nouveau dossier de destination")
  gtk_widget_set_hexpand(ui.exportPath,1)
  gtk_box_append(output,ui.exportPath)
  discard labelButton(output,"Exporter",cast[pointer](exportClicked))
  ui.status = label("Prêt")
  gtk_box_append(body,ui.status)
  discard g_signal_connect_data(ui.window,"close-request",cast[pointer](windowClose),nil,nil,0)
  enableEditing(false)
  status("Saisissez un identifiant puis cliquez sur Nouveau.")
  gtk_window_present(ui.window)

ui.root = getEnv("NF2_ROOT",getCurrentDir()/".nf2").absolutePath
ui.binary = getEnv("NF2_BINARY",getAppDir()/"nf")
ui.smoke = "--smoke" in commandLineParams()
if ui.smoke:
  for arg in commandLineParams():
    if arg.startsWith("--project:"): ui.initialRun = arg.split(':',1)[1]
ui.store = openStore(ui.root)
ui.completed = initHashSet[string]()
gtk_init()
ui.loop = g_main_loop_new(nil,0)
create()
report(refresh)
let timer = g_timeout_add(330,tick,nil)
g_main_loop_run(ui.loop)
discard g_source_remove(timer)
gtk_window_destroy(ui.window)
g_main_loop_unref(ui.loop)
ui.store.close()
if ui.smoke:
  if ui.smokeOk: echo "STUDIO_NATIVE_OK"
  else: quit 3
