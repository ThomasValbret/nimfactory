import std/[json, os, osproc, strutils, sysrand, sets, tables]
import nf2/[contracts,store,gtk,runner]

type View = object
  window, chooser, project, budget, prompt, status, editor, filePath, timeline, graph, workflow, notebook,
    buildButton, amendButton, importPath, exportPath, edgeTarget, edgeSource: Widget
  store: Store
  child: Process
  root,binary, run, focusCommand, shownPlan, draft, draftedRun, currentFile, version, capture: string
  plan: JsonNode
  completed: HashSet[string]
  loop: pointer
  smoke, smokeOk, syncing: bool
  selections: int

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

proc selectCurrent() =
  if ui.run.len == 0: return
  let r = ui.store.inspect(ui.run)
  let evidence = r["events"]
  let rev = if evidence.len > 0: $evidence[^1]["seq"] else: "0"
  if ui.version == ui.run & ":" & rev: return
  ui.version = ui.run & ":" & rev
  ui.plan = r.getOrDefault("plan")
  if ui.shownPlan != ui.run:
    ui.shownPlan = ui.run
    ui.workflow.setText(if ui.plan != nil: pretty(ui.plan) else: "")
  elif ui.plan != nil and ui.workflow.text.len == 0:
    ui.workflow.setText(pretty(ui.plan))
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

proc refresh() =
  let rows = ui.store.rows("SELECT id,project,state,command FROM runs ORDER BY rowid DESC LIMIT 200")
  for row in rows:
    if ui.focusCommand.len > 0 and row[3] == ui.focusCommand:
      ui.run = row[0]
      ui.focusCommand = ""
      gtk_editable_set_text(ui.project,row[1].cstring)
  if ui.selections != rows.len or (ui.run.len > 0 and ui.run != picked()):
    ui.syncing = true
    gtk_combo_box_text_remove_all(ui.chooser)
    ui.selections = rows.len
    for row in rows:
      let caption = row[1] & " · " & row[0][0..7]
      gtk_combo_box_text_append(ui.chooser,row[0].cstring,caption.cstring)
    if ui.run.len > 0: discard gtk_combo_box_set_active_id(ui.chooser,ui.run.cstring)
    elif rows.len > 0:
      gtk_combo_box_set_active(ui.chooser,0)
      ui.run = picked()
    ui.syncing = false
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

proc start(amend: bool; useWorkflow = false) =
  require(ui.child == nil,"Travail déjà lancé par cette fenêtre")
  require(ui.prompt.text.strip.len > 0,"Saisissez une demande")
  let project = ui.project.entryText.strip
  let budget = parseBiggestInt(ui.budget.entryText)
  require(budget >= 0,"Budget positif ou nul attendu")
  ui.focusCommand = newId()
  var args = @[if amend: "amend" else: "build","--root:" & ui.root,
    "--command:" & ui.focusCommand,"--prompt:" & ui.prompt.text,"--budget:" & $budget]
  if amend:
    require(ui.run.len > 0,"Choisissez une mission")
    args.add "--run:" & ui.run
  else:
    require(identifier(project),"Identifiant du projet requis")
    args.add "--project:" & project
    let fromPath = ui.importPath.entryText.strip
    if fromPath.len > 0: args.add "--import:" & fromPath
  if useWorkflow:
    let draft = parseJson(ui.workflow.text)
    discard decodePlan(draft,"auto")
    createDir(ui.root/"workflows")
    let path = ui.root/"workflows"/(ui.focusCommand & ".json")
    writeFile(path,$draft)
    args.add "--workflow:" & path
  ui.child = startProcess(ui.binary,args=args,options={poParentStreams})
  gtk_widget_set_sensitive(ui.buildButton,0)
  gtk_widget_set_sensitive(ui.amendButton,0)
  status("Mission envoyée")

proc submit(w: Widget; data: pointer) {.cdecl.} = report(proc() = start(false))
proc amend(w: Widget; data: pointer) {.cdecl.} = report(proc() = start(true))
proc useWorkflow(w: Widget; data: pointer) {.cdecl.} = report(proc() = start(false,true))
proc selection(w: Widget; data: pointer) {.cdecl.} =
  if ui.syncing: return
  report(proc() =
    ui.run = picked()
    if ui.run.len > 0: gtk_editable_set_text(ui.project,ui.store.runRow(ui.run)[0].cstring)
    selectCurrent())
proc pause(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    ui.store.stop(ui.run,"pause")
    status("Pause demandée"))
proc cancel(w: Widget; data: pointer) {.cdecl.} = report(proc() = ui.store.stop(ui.run,"cancel"))
proc resumeClicked(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    require(ui.child == nil,"Travail déjà actif")
    require(ui.run.len > 0,"Choisissez une mission")
    ui.child = startProcess(ui.binary,args=["resume","--root:" & ui.root,"--run:" & ui.run],options={poParentStreams})
    status("Reprise demandée"))

proc exportClicked(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    let dest = ui.exportPath.entryText.strip
    require(dest.len > 0,"Saisissez le dossier de destination")
    require(ui.child == nil,"Une commande est déjà active")
    ui.child = startProcess(ui.binary,args=["export","--root:" & ui.root,"--run:" & ui.run,"--dest:" & dest],
      options={poParentStreams})
    status("Export demandé"))

proc changeEdge(remove: bool) =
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

proc openFile(w: Widget; data: pointer) {.cdecl.} =
  report(proc() =
    require(ui.store.runRow(ui.run)[2] == "done","Choisissez une livraison")
    let original = ui.root/"runs"/ui.run/"published"/"source"
    if ui.draftedRun != ui.run:
      ui.draft = ui.root/"drafts"/(ui.run & "-" & newId())
      putFiles(ui.draft,snapshot(original))
      ui.draftedRun = ui.run
    let path = ui.filePath.entryText
    require(pathValid(path) and fileExists(ui.draft/path),"Fichier absent. Exemple src/main.nim")
    ui.currentFile = path
    ui.editor.setText(readFile(ui.draft/path))
    let l = gtk_source_language_manager_guess_language(gtk_source_language_manager_get_default(),path.cstring,nil)
    gtk_source_buffer_set_language(gtk_text_view_get_buffer(ui.editor),l)
    gtk_notebook_set_current_page(ui.notebook,0)
    status("Brouillon de " & path))
proc saveFile(w:Widget; data:pointer) {.cdecl.} =
  report(proc() =
    require(ui.draftedRun == ui.run and ui.currentFile.len > 0,"Ouvrez un fichier de cette livraison")
    putFiles(ui.draft,[FileData(path:ui.currentFile,content:ui.editor.text)])
    gtk_editable_set_text(ui.importPath,ui.draft.cstring)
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
        status(if code == 0: "Commande terminée" else: "Commande arrêtée · consulter les preuves")
    refresh())
  if ui.smoke and gtk_widget_get_mapped(ui.window) == 1:
    ui.smokeOk = true
    g_main_loop_quit(ui.loop)
  1
proc windowClose(w:Widget; data:pointer): cint {.cdecl.} =
  g_main_loop_quit(ui.loop)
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
  gtk_window_present(ui.window)

ui.root = getEnv("NF2_ROOT",getCurrentDir()/".nf2").absolutePath
ui.binary = getEnv("NF2_BINARY",getAppDir()/"nf")
ui.smoke = "--smoke" in commandLineParams()
if ui.smoke:
  for arg in commandLineParams():
    if arg.startsWith("--project:"): ui.run = arg.split(':',1)[1]
ui.store = openStore(ui.root)
ui.completed = initHashSet[string]()
gtk_init()
ui.loop = g_main_loop_new(nil,0)
create()
let timer = g_timeout_add(330,tick,nil)
g_main_loop_run(ui.loop)
discard g_source_remove(timer)
gtk_window_destroy(ui.window)
g_main_loop_unref(ui.loop)
ui.store.close()
if ui.smoke:
  if ui.smokeOk: echo "STUDIO_NATIVE_OK"
  else: quit 3
