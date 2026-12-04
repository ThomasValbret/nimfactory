## Lightweight lexical highlighting, not a language server.
import std/strutils

proc escapeCode*(s: string): string =
  s.multiReplace([("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"),
    ("\"", "&quot;"), ("'", "&#39;")])

proc highlightCode*(body, path: string): string =
  # Large files remain editable but avoid a multi-megabyte token DOM.
  if body.len > 64 * 1024: return escapeCode(body)
  let ext = path.toLowerAscii.split('.')[^1]
  if ext notin ["nim", "nims", "py", "js", "ts", "json", "c", "h", "cpp", "rs", "go", "sh"]:
    return escapeCode(body)
  const words = ["proc", "func", "template", "macro", "iterator", "type", "object",
    "ref", "ptr", "var", "let", "const", "import", "from", "include", "export",
    "when", "if", "elif", "else", "for", "while", "case", "of", "return", "raise",
    "try", "except", "finally", "defer", "discard", "yield", "break", "continue",
    "def", "class", "async", "await", "function", "public", "private", "struct",
    "enum", "match", "fn", "use", "package", "switch", "catch", "new", "in",
    "and", "or", "not", "is", "as", "with", "true", "false", "nil", "null",
    "True", "False", "None", "pass", "self"]
  var i = 0
  template emit(kind: string; start: int) =
    result.add("<span class='tok-" & kind & "'>" & escapeCode(body[start ..< i]) & "</span>")
  while i < body.len:
    let start = i
    let ch = body[i]
    if (ch == '#' and ext in ["nim", "nims", "py", "sh"]) or
       (ch == '/' and i + 1 < body.len and body[i+1] == '/' and ext notin ["json", "py"]):
      while i < body.len and body[i] != '\n': inc i
      emit("comment", start)
    elif ch in {'"', '\''}:
      inc i
      while i < body.len:
        if body[i] == '\\' and i + 1 < body.len: i += 2
        elif body[i] == ch:
          inc i
          break
        elif body[i] == '\n': break
        else: inc i
      emit("string", start)
    elif ch in {'0'..'9'}:
      inc i
      while i < body.len and body[i] in {'0'..'9', '.', '_'}: inc i
      emit("number", start)
    elif ch in {'a'..'z', 'A'..'Z', '_'}:
      inc i
      while i < body.len and body[i] in {'a'..'z', 'A'..'Z', '_', '0'..'9'}: inc i
      if body[start ..< i] in words: emit("keyword", start)
      else: result.add(escapeCode(body[start ..< i]))
    else:
      inc i
      # Preserve UTF-8 bytes together; Nim JS uses byte strings.
      while i < body.len and ord(body[i]) in 128..191: inc i
      result.add(escapeCode(body[start ..< i]))
