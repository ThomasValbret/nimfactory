import std/[os,strutils]
type Widget = pointer
{.push importc,cdecl,dynlib:"libgtk-4.so.1".}
proc gtk_init()
proc gtk_window_new(): Widget
proc gtk_window_set_title(w:Widget;t:cstring)
proc gtk_window_set_default_size(w:Widget;x,y:cint)
proc gtk_window_set_child(w,child:Widget)
proc gtk_window_present(w:Widget)
proc gtk_box_new(kind,spacing:cint):Widget
proc gtk_box_append(w,child:Widget)
proc gtk_entry_new():Widget
proc gtk_editable_get_text(w:Widget):cstring
proc gtk_button_new_with_label(s:cstring):Widget
proc gtk_label_new(s:cstring):Widget
proc gtk_label_set_text(w:Widget;s:cstring)
{.pop.}
{.push importc,cdecl,dynlib:"libglib-2.0.so.0".}
proc g_main_loop_new(c:pointer;running:cint):pointer
proc g_main_loop_run(p:pointer)
proc g_main_loop_quit(p:pointer)
proc g_timeout_add(ms:cuint;cb,arg:pointer):cuint
{.pop.}
proc g_signal_connect_data(w:Widget;s:cstring;cb,arg,notify:pointer;flags:cint):culong {.importc,cdecl,dynlib:"libgobject-2.0.so.0".}
let storage=getEnv("NF_DATA_DIR",".") / "counter.txt"
var n=if fileExists(storage):parseInt(readFile(storage)) else:0
if "--report" in commandLineParams(): echo n; quit(0)
gtk_init()
let win=gtk_window_new()
let loop=g_main_loop_new(nil,0)
let box=gtk_box_new(1,8)
let field=gtk_entry_new()
let label=gtk_label_new(("Count " & $n).cstring)
let add=gtk_button_new_with_label("Add")
let close=gtk_button_new_with_label("Close")
proc increment(w:Widget;a:pointer) {.cdecl.} =
  try:
    n+=parseInt($gtk_editable_get_text(field))
    writeFile(storage,$n)
    gtk_label_set_text(label,("Count " & $n).cstring)
  except ValueError: discard
proc finish(w:Widget;a:pointer) {.cdecl.}=g_main_loop_quit(loop)
proc smoke(a:pointer):cint {.cdecl.} =
  echo "NF_UI_READY"
  g_main_loop_quit(loop)
  return 0
gtk_window_set_title(win,"Counter")
gtk_window_set_default_size(win,340,210)
gtk_window_set_child(win,box)
for child in [field,add,label,close]: gtk_box_append(box,child)
discard g_signal_connect_data(add,"clicked",cast[pointer](increment),nil,nil,0)
discard g_signal_connect_data(close,"clicked",cast[pointer](finish),nil,nil,0)
gtk_window_present(win)
if "--nf-smoke" in commandLineParams(): discard g_timeout_add(570,cast[pointer](smoke),nil)
g_main_loop_run(loop)
