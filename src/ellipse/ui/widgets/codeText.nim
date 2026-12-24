## Monospace code spans for code-form editors: a line of colored,
## optionally clickable runs laid out on a fixed cell grid. The face
## is WidgetUi.codeFont (nil -> ui.font); glyphs are device-snapped
## by font.drawWidgetRunes, and every run paints a 1px-offset shadow
## pass under its ink so text stays Readable on busy panels.

import std/[hashes, sets, strutils, unicode]
import ./context

const
  CodeFontSize* = 14'f32
  CodeLineHeight* = 22'f32
  CodeShadow* = color(0, 0, 0, 0.35'f32)

type
  CodeRun* = object
    text*: string
    capture*: string ## tree-sitter capture for syntaxColor; "" = theme text
    hotspot*: string ## "" = plain text; else CodeLine reports it via clicked

  CodeLine* = seq[CodeRun]

proc codeFace*(ui: WidgetUi): WidgetFont =
  if ui.codeFont != nil: ui.codeFont else: ui.font

proc codeCellWidth*(ui: WidgetUi; size = CodeFontSize): float32 =
  let face = ui.codeFace
  if face == nil: return size * 0.6'f32
  result = face.textWidth("M", size)
  if result <= 0: result = size * 0.6'f32

proc codeRunWidth*(ui: WidgetUi; text: string; size = CodeFontSize): float32 =
  if text.len == 0: return 0
  let measured = ui.codeFace.textWidth(text, size)
  result = max(ui.codeCellWidth(size) * text.toRunes.len.float32, measured)

proc codeTextPaint*(ui: WidgetUi; text: string; capture: string;
                    size = CodeFontSize; dim = false): DrawCommand =
  let face = ui.codeFace
  let ink = if dim: ui.theme.muted else: syntaxColor(ui.theme, capture)
  let runes = text.toRunes
  CustomDraw(signature: hash((text, capture, size, dim,
      ink.r, ink.g, ink.b, ink.a)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect;
                options: DrawOptions) =
    if face == nil or runes.len == 0: return
    let prevClip = artist.drawClip
    artist.setDrawClip(some(if prevClip.isSome:
      intersect(bounds, prevClip.get) else: bounds))
    face.drawWidgetRunes(artist, runes,
      rect(bounds.x, bounds.y + 1'f32, bounds.w, bounds.h), size,
      CodeShadow)
    face.drawWidgetRunes(artist, runes, bounds, size, ink)
    artist.setDrawClip(prevClip))

proc codeCellWidth*(size = CodeFontSize): float32 =
  currentUi().codeCellWidth(size)

proc codeRunWidth*(text: string; size = CodeFontSize): float32 =
  currentUi().codeRunWidth(text, size)

proc codeTextPaint*(text: string; capture: string;
                    size = CodeFontSize; dim = false): DrawCommand =
  currentUi().codeTextPaint(text, capture, size, dim)

widget CodeTextRun(text: string, capture = "", size = CodeFontSize,
                   dim = false) -> WidgetNode {.category = "display", Region.}:
  box(WidgetId(), width = px(codeRunWidth(text, size)),
      height = px(CodeLineHeight)):
    codeTextPaint(text, capture, size, dim)

widget CodeSpan(text: string, capture = "", hotspot = "",
                size = CodeFontSize, active = false) -> WidgetNode {.category = "display", Focusable, Interactive, Region.}:
  emits SpanActivated(hotspot: string)
  noteCursor(id, CursorKind.Pointer)
  let open = active or (hotspot.len > 0 and interaction.hovered)
  if hotspot.len > 0 and activated(id):
    emit SpanActivated(hotspot: hotspot)
  box(id, id = id, width = px(codeRunWidth(text, size)),
      height = px(CodeLineHeight)):
    if open:
      fill(withAlpha(theme.accent, if active: 0.22'f32 else: 0.12'f32))
    codeTextPaint(text, capture, size)

widget CodeLineWidget(runs: CodeLine, idBase: string, clicked: var string,
                clickedId: var WidgetId, openHotspot = "",
                size = CodeFontSize) -> WidgetNode {.category = "display", Region.}:
  ## clickedId receives the exact span widget id that fired, so
  ## callers can anchor a popover at the edit site
  var hit = ""
  var hitId = WidgetId()
  var nodes: seq[WidgetNode]
  for i, run in runs:
    if run.hotspot.len > 0:
      let hs = run.hotspot
      let sid = childId(idBase, $i)
      let node = CodeSpan(sid, run.text, run.capture, hs,
                          size, active = hs == openHotspot):
        event SpanActivated(e):
          hit = e.hotspot
          hitId = sid
      nodes.add node
    else:
      nodes.add CodeTextRun(run.text, run.capture, size)
  if hit.len > 0:
    clicked = hit
    clickedId = hitId
  row(nodes, gap = 0'px)

const NimKeywords = ["widget", "proc", "func", "method", "iterator", "template",
  "macro", "emits", "event", "handleEvents", "defineEvent", "return", "if",
  "elif", "else", "case", "of", "when", "while", "for", "in", "let", "var",
  "const", "discard", "import", "from", "export", "type", "object", "enum",
  "block", "break", "continue", "try", "except", "finally", "raise", "using",
  "bind", "include", "not", "and", "or", "is", "isnot", "notin", "concept",
  "converter", "static", "yield", "defer", "asm", "generic"].toHashSet

proc nimLineRuns*(text: string): CodeLine =
  var i = 0
  let n = text.len
  while i < n:
    let c = text[i]
    if c == ' ' or c == '\t':
      var j = i
      while j < n and text[j] in {' ', '\t'}: inc j
      if text[i ..< j].len > 0: result.add CodeRun(text: text[i ..< j], capture: "")
      i = j
    elif c == '"':
      var j = i + 1
      while j < n:
        if text[j] == '\\': j += 2; continue
        if text[j] == '"': inc j; break
        inc j
      if text[i ..< min(j, n)].len > 0: result.add CodeRun(text: text[i ..< min(j, n)], capture: "@string")
      i = j
    elif c == '#':
      if text[i ..< n].len > 0: result.add CodeRun(text: text[i ..< n], capture: "@comment")
      i = n
    elif c.isAlphaAscii or c == '_':
      var j = i
      while j < n and (text[j].isAlphaNumeric or text[j] == '_'): inc j
      let word = text[i ..< j]
      var cap = "@variable"
      if word in NimKeywords: cap = "@keyword"
      elif word in ["true", "false", "nil"]: cap = "@constant"
      elif word[0].isUpperAscii: cap = "@type"
      elif j < n and text[j] == '(': cap = "@function"
      if word.len > 0: result.add CodeRun(text: word, capture: cap)
      i = j
    elif c.isDigit:
      var j = i
      while j < n and (text[j].isAlphaNumeric or text[j] in {'.', '_', '\''}):
        inc j
      if text[i ..< j].len > 0: result.add CodeRun(text: text[i ..< j], capture: "@number")
      i = j
    elif c in {'=', '<', '>', '!', '+', '-', '*', '/', '%', '$', '&', '|', '^', '~'}:
      var j = i
      while j < n and text[j] in {'=', '<', '>', '!', '+', '-', '*', '/', '%', '$', '&', '|', '^', '~'}:
        inc j
      if text[i ..< j].len > 0: result.add CodeRun(text: text[i ..< j], capture: "@operator")
      i = j
    else:
      if text[i ..< i + 1].len > 0: result.add CodeRun(text: text[i ..< i + 1], capture: "@punctuation")
      inc i

proc codeLinesOf*(text: string): seq[CodeLine] =
  var body = text
  while body.len > 0 and body[^1] in {'\n', '\r'}:
    body.setLen(body.len - 1)
  for line in body.splitLines:
    result.add nimLineRuns(line)
