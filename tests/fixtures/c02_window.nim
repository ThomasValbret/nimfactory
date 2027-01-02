# Synthetic window, no event oracles or access to the registry.
import std/os
{.push importc, cdecl, dynlib:"libgtk-4.so.1".}
proc gtk_init()
proc gtk_window_new(): pointer
proc gtk_window_set_default_size(w: pointer; x, y: cint)
proc gtk_window_present(w: pointer)
proc gtk_widget_get_mapped(w: pointer): cint
{.pop.}
proc g_main_context_iteration(ctx: pointer; wait: cint): cint {.importc, cdecl, dynlib:"libglib-2.0.so.0".}
if paramStr(1) == "--nf-smoke":
  gtk_init()
  let w = gtk_window_new()
  gtk_window_set_default_size(w,360,240)
  gtk_window_present(w)
  for i in 1..90:
    discard g_main_context_iteration(nil,0)
    sleep(10)
  if gtk_widget_get_mapped(w) != 1: quit(4)
  echo "NF_UI_READY"
else:
  echo "ok"
