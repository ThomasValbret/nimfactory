## Interface GTK4 et GtkSourceView utilisée par le client natif Linux.
const Gtk = "libgtk-4.so.1"
const GObject = "libgobject-2.0.so.0"
const GLib = "libglib-2.0.so.0"
const Source = "libgtksourceview-5.so.0"
const Cairo = "libcairo.so.2"

type Widget* = pointer
type Iter* = object
  storage: array[24,pointer]

{.push cdecl, importc, dynlib: Gtk.}
proc gtk_init*()
proc gtk_window_new*(): Widget
proc gtk_window_set_title*(w: Widget; title: cstring)
proc gtk_window_set_default_size*(w: Widget; width,height: cint)
proc gtk_window_set_child*(w,child: Widget)
proc gtk_window_present*(w: Widget)
proc gtk_window_destroy*(w: Widget)
proc gtk_box_new*(orientation,spacing: cint): Widget
proc gtk_box_append*(w,child: Widget)
proc gtk_paned_new*(orientation: cint): Widget
proc gtk_paned_set_start_child*(w,child: Widget)
proc gtk_paned_set_end_child*(w,child: Widget)
proc gtk_paned_set_position*(w: Widget; position: cint)
proc gtk_button_new_with_label*(label: cstring): Widget
proc gtk_label_new*(label: cstring): Widget
proc gtk_label_set_text*(w: Widget; label: cstring)
proc gtk_label_set_xalign*(w: Widget; x: cfloat)
proc gtk_label_set_wrap*(w: Widget; wrap: cint)
proc gtk_editable_set_enable_undo*(w: Widget; enabled: cint)
proc gtk_text_buffer_set_enable_undo*(buffer: Widget; enabled: cint)
proc gtk_entry_new*(): Widget
proc gtk_entry_set_placeholder_text*(w: Widget; text: cstring)
proc gtk_editable_get_text*(w: Widget): cstring
proc gtk_editable_set_text*(w: Widget; text: cstring)
proc gtk_scrolled_window_new*(): Widget
proc gtk_scrolled_window_set_child*(w,child: Widget)
proc gtk_notebook_new*(): Widget
proc gtk_notebook_append_page*(w,child,title: Widget): cint
proc gtk_notebook_set_current_page*(w: Widget; page: cint)
proc gtk_text_view_new*(): Widget
proc gtk_text_view_get_buffer*(w: Widget): Widget
proc gtk_text_view_set_monospace*(w: Widget; enabled: cint)
proc gtk_text_view_set_editable*(w: Widget; enabled: cint)
proc gtk_text_view_set_wrap_mode*(w: Widget; enabled: cint)
proc gtk_text_buffer_set_text*(w: Widget; text: cstring; len: cint)
proc gtk_text_buffer_get_bounds*(w: Widget; start,stop: ptr Iter)
proc gtk_text_buffer_get_text*(w: Widget; start,stop: ptr Iter; hidden: cint): cstring
proc gtk_widget_set_size_request*(w: Widget; width,height: cint)
proc gtk_widget_set_hexpand*(w: Widget; enabled: cint)
proc gtk_widget_set_vexpand*(w: Widget; enabled: cint)
proc gtk_widget_set_sensitive*(w: Widget; enabled: cint)
proc gtk_widget_set_margin_top*(w: Widget; n: cint)
proc gtk_widget_set_margin_bottom*(w: Widget; n: cint)
proc gtk_widget_set_margin_start*(w: Widget; n: cint)
proc gtk_widget_set_margin_end*(w: Widget; n: cint)
proc gtk_widget_add_css_class*(w: Widget; style: cstring)
proc gtk_widget_queue_draw*(w: Widget)
proc gtk_widget_get_mapped*(w: Widget): cint
proc gtk_drawing_area_new*(): Widget
proc gtk_drawing_area_set_content_height*(w: Widget; height: cint)
proc gtk_drawing_area_set_draw_func*(w: Widget;
  fn: proc(area: Widget; cr: pointer; width,height: cint; data: pointer) {.cdecl.}; data, destroy: pointer)
proc gtk_combo_box_text_new*(): Widget
proc gtk_combo_box_text_append*(w: Widget; id,label: cstring)
proc gtk_combo_box_text_remove_all*(w: Widget)
proc gtk_combo_box_get_active_id*(w: Widget): cstring
proc gtk_combo_box_set_active_id*(w: Widget; id: cstring): cint
proc gtk_combo_box_set_active*(w: Widget; index: cint)
{.pop.}

{.push cdecl, importc, dynlib: Source.}
proc gtk_source_view_new*(): Widget
proc gtk_source_view_set_show_line_numbers*(w: Widget; value: cint)
proc gtk_source_view_set_auto_indent*(w: Widget; value: cint)
proc gtk_source_view_set_highlight_current_line*(w: Widget; value: cint)
proc gtk_source_language_manager_get_default*(): Widget
proc gtk_source_language_manager_guess_language*(manager: Widget; filename,mime: cstring): Widget
proc gtk_source_buffer_set_language*(buffer,language: Widget)
{.pop.}

proc g_signal_connect_data*(w: Widget; signal: cstring; callback, data,destroy: pointer;
  flags: cint): culong {.cdecl,importc,dynlib:GObject.}
{.push cdecl, importc, dynlib: GLib.}
proc g_free*(p: pointer)
proc g_main_loop_new*(context: pointer; running: cint): pointer
proc g_main_loop_run*(loop: pointer)
proc g_main_loop_quit*(loop: pointer)
proc g_main_loop_unref*(loop: pointer)
proc g_timeout_add*(ms: cuint; callback: proc(data: pointer): cint {.cdecl.}; data: pointer): cuint
proc g_source_remove*(id: cuint): cint
{.pop.}
{.push cdecl, importc, dynlib: Cairo.}
proc cairo_set_source_rgb*(cr: pointer;r,g,b: cdouble)
proc cairo_set_line_width*(cr: pointer; width: cdouble)
proc cairo_move_to*(cr: pointer; x,y: cdouble)
proc cairo_line_to*(cr: pointer; x,y: cdouble)
proc cairo_rectangle*(cr: pointer; x,y,w,h: cdouble)
proc cairo_fill*(cr: pointer)
proc cairo_stroke*(cr: pointer)
proc cairo_set_font_size*(cr: pointer; size: cdouble)
proc cairo_show_text*(cr: pointer; text: cstring)
{.pop.}

proc text*(v: Widget): string =
  let buffer = gtk_text_view_get_buffer(v)
  var a,b: Iter
  gtk_text_buffer_get_bounds(buffer,addr a,addr b)
  let p = gtk_text_buffer_get_text(buffer,addr a,addr b,1)
  result = $p
  g_free(cast[pointer](p))
proc setText*(v: Widget; body: string) =
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(v),body.cstring,cint body.len)
proc label*(title: string): Widget =
  result = gtk_label_new(title.cstring)
  gtk_label_set_xalign(result,0)
  gtk_label_set_wrap(result,1)
proc narrow*(v: Widget; margin: cint) =
  gtk_widget_set_margin_start(v,margin)
  gtk_widget_set_margin_end(v,margin)
  gtk_widget_set_margin_top(v,margin)
  gtk_widget_set_margin_bottom(v,margin)
proc tab*(note,w: Widget; title: string) =
  let scroll = gtk_scrolled_window_new()
  gtk_scrolled_window_set_child(scroll,w)
  discard gtk_notebook_append_page(note,scroll,gtk_label_new(title.cstring))
proc entry*(hint: string): Widget =
  result = gtk_entry_new()
  gtk_entry_set_placeholder_text(result,hint.cstring)
