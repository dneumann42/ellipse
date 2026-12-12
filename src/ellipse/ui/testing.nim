## Programmatic input simulation for Ellipse UIs (headless testing).
##
## A UiSim owns a WidgetUi and a draw proc. Each send/click/typeText
## call runs whole frames through the real widget runtime
## (beginWidgets + build + resolveOnly), one SDL-style event per
## frame by default, settling afterwards while the runtime wants
## more frames. Widgets therefore see exactly the WidgetInput the
## application loop would hand them: focus by click, key routing,
## region caching and watched-state reruns all behave as in the app.
##
## Keys are written in Emacs notation (see parseEmacsKey):
##
##   let sim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
##     TreeEditor(widgetId("tree"), ui, state))
##   discard sim.idle()
##   sim.click(widgetId("tree"))
##   sim.sendKeys("C-a M-f C-M-d RET")
##   sim.typeText("echo 1")
##
## sendKeys splits on spaces: modifier chords (C-f, M-b, C-M-u,
## S-Tab), named keys (RET, Up, PgDn, F5), single printable
## characters (typed as Text), and longer bare tokens (typed
## character by character, so "C-f hello C-b" types hello). Use
## typeText for arbitrary text containing spaces. sendBatch delivers
## several key events in one frame, for tests that care about
## multi-event frames.

import std/[options, sets, strutils]
import ./widgets/context
export context, options

type
  SimDraw* = proc (ui: var WidgetUi): WidgetNode {.closure.}
    ## The page under test: declares the widget tree for one frame.

  UiSim* = ref object
    ui*: WidgetUi
    viewport*: Rect
    visible*: Rect
    draw*: SimDraw
    pointer*: Vec2          ## last simulated pointer position
    lastRan*: HashSet[string]
      ## Names of widgets that ran in the most recent frame (debug
      ## flashes; pass-through runs of ancestors are excluded).

proc newUiSim*(draw: SimDraw; viewport = rect(0, 0, 1280, 720)): UiSim =
  ## A headless sim over draw, with the debug overlay on so
  ## lastRan/frame results name the widgets each frame ran.
  result = UiSim(viewport: viewport, visible: viewport, draw: draw,
    pointer: vec2(-1, -1))
  result.ui.gui.debug = true

proc collectRan(s: UiSim): HashSet[string] =
  result = initHashSet[string]()
  for flash in s.ui.gui.runtime.flashes:
    if flash.reason != Descendant:
      result.incl flash.name

proc frame*(s: UiSim; input: WidgetInput): HashSet[string] =
  ## Runs exactly one frame with input and returns the widgets that
  ## ran in it.
  s.ui.gui.runtime.flashes.setLen(0)
  s.ui.beginWidgets(s.viewport, s.visible, input)
  let tree = s.ui.gui.build:
    s.draw(s.ui)
  s.ui.gui.resolveOnly(tree)
  result = s.collectRan()
  s.lastRan = result

proc idle*(s: UiSim): HashSet[string] =
  ## One frame with no new input at the current pointer position.
  result = s.frame(WidgetInput(pointer: s.pointer))

proc settle*(s: UiSim; maxFrames = 8): HashSet[string] =
  ## Idles while the runtime still wants frames (follow-up runs from
  ## watched writes and event handlers), at most maxFrames times.
  result = initHashSet[string]()
  for _ in 0 ..< maxFrames:
    if not s.ui.gui.frameWanted(): break
    for name in s.idle(): result.incl name

proc sendBatch*(s: UiSim; evs: openArray[KeyEvent]): HashSet[string] =
  ## Delivers evs together in a single frame, then settles.
  result = s.frame(WidgetInput(pointer: s.pointer, keys: @evs))
  for name in s.settle(): result.incl name

proc sendKey*(s: UiSim; ev: KeyEvent): HashSet[string] =
  ## Delivers one key event in its own frame, then settles.
  result = s.sendBatch([ev])

proc sendRelease*(s: UiSim; ev: KeyEvent): HashSet[string] =
  ## Delivers one key-release event in its own frame, then settles.
  result = s.frame(WidgetInput(pointer: s.pointer, released: @[ev]))
  for name in s.settle(): result.incl name

# ------------------------------------------------------------ Emacs keys

proc namedKind(name: string): KeyEventKind =
  ## Emacs key names (lowercase, brackets already stripped).
  case name
  of "ret", "return", "enter": Enter
  of "esc", "escape": Escape
  of "tab": Tab
  of "del", "backspace", "bs": Backspace
  of "delete": Delete
  of "ins", "insert": Insert
  of "left": Left
  of "right": Right
  of "up": Up
  of "down": Down
  of "home": Home
  of "end": End
  of "prior", "pageup", "pgup": PageUp
  of "next", "pagedown", "pgdn": PageDown
  of "f1": F1
  of "f2": F2
  of "f3": F3
  of "f4": F4
  of "f5": F5
  of "f6": F6
  of "f7": F7
  of "f8": F8
  of "f9": F9
  of "f10": F10
  of "f11": F11
  of "f12": F12
  else: None

proc isNamedKey(name: string): bool =
  name in ["spc", "space"] or namedKind(name) != None

proc lowerAsciiOne(c: char): char =
  if c in {'A' .. 'Z'}: char(ord(c) + 32) else: c

proc parseEmacsKey*(spec: string): KeyEvent =
  ## Parses one Emacs-style key: optional C-/M-/S- modifier prefixes
  ## (any combination, e.g. C-M-S-f), then a single character or a
  ## named key (RET, Up, <down>, PgDn, SPC, DEL for Backspace,
  ## Delete). Raises ValueError on a spec that is neither. A plain
  ## character becomes a Text event (the character as typed, so A
  ## is capital A); with Ctrl/Alt it becomes a Letter chord carrying
  ## the unshifted character, the same shape the SDL translator
  ## produces.
  let trimmed = spec.strip()
  if trimmed.len == 0:
    raise newException(ValueError, "empty key spec")
  var ctrl, alt, shift = false
  var i = 0
  while i + 1 < trimmed.len and trimmed[i + 1] == '-':
    case lowerAsciiOne(trimmed[i])
    of 'c': ctrl = true
    of 'm': alt = true
    of 's': shift = true
    else: break
    i += 2
  var key = trimmed[i .. ^1]
  if key.len >= 2 and key[0] == '<' and key[^1] == '>':
    key = key[1 ..< key.len - 1]
  let lk = key.toLowerAscii()
  if lk == "spc" or lk == "space":
    if ctrl or alt:
      return KeyEvent(kind: Letter, ch: ' ', ctrl: ctrl, alt: alt,
        shift: shift)
    return KeyEvent(kind: Text, text: " ")
  let named = namedKind(lk)
  if named != None:
    return KeyEvent(kind: named, ctrl: ctrl, alt: alt, shift: shift)
  if key.len != 1:
    raise newException(ValueError, "unknown key spec: " & spec)
  if ctrl or alt:
    # The SDL translator reports the unshifted character with Shift
    # as a flag, and shifted punctuation by its unshifted key
    # (M-< is Shift+Comma, M-> is Shift+Period on a US board).
    var chordShift = shift
    var chord = lowerAsciiOne(key[0])
    if key[0] in {'A' .. 'Z'}:
      chordShift = true
    elif chord == '<':
      chord = ','
      chordShift = true
    elif chord == '>':
      chord = '.'
      chordShift = true
    return KeyEvent(kind: Letter, ch: chord,
      ctrl: ctrl, alt: alt, shift: chordShift)
  let ch = if shift and key[0] in {'a' .. 'z'}:
    char(ord(key[0]) - 32) else: key[0]
  KeyEvent(kind: Text, text: $ch)

proc hasModifierPrefix(token: string): bool =
  token.len > 2 and token[1] == '-' and
    lowerAsciiOne(token[0]) in {'c', 'm', 's'}

proc tokenName(token: string): string =
  result = token.toLowerAscii()
  if result.len >= 2 and result[0] == '<' and result[^1] == '>':
    result = result[1 ..< result.len - 1]

proc isTextToken(token: string): bool =
  token.len > 1 and not hasModifierPrefix(token) and
    not isNamedKey(tokenName(token))

proc parseEmacsKeys*(spec: string): seq[KeyEvent] =
  ## Parses a space-separated Emacs key sequence. Chord and named-key
  ## tokens become one event each; longer bare tokens are literal
  ## text typed character by character. Raises ValueError on a bad
  ## chord.
  for token in spec.splitWhitespace():
    if isTextToken(token):
      for c in token:
        result.add KeyEvent(kind: Text, text: $c)
    else:
      result.add parseEmacsKey(token)

proc sendKey*(s: UiSim; spec: string): HashSet[string] =
  ## Sends one Emacs key ("C-f", "M-Left", "RET", "x").
  result = s.sendKey(parseEmacsKey(spec))

proc sendKeys*(s: UiSim; spec: string): HashSet[string] =
  ## Sends an Emacs key sequence ("C-a M-f C-e"), one key per frame.
  result = initHashSet[string]()
  for ev in parseEmacsKeys(spec):
    for name in s.sendKey(ev): result.incl name

proc typeText*(s: UiSim; text: string): HashSet[string] =
  ## Types text character by character, one frame per character:
  ## newline is Enter, tab is Tab, everything else is a Text event,
  ## matching what the SDL translator hands the widgets.
  result = initHashSet[string]()
  for c in text:
    var ev: KeyEvent
    if c == '\n':
      ev = KeyEvent(kind: Enter)
    elif c == '\t':
      ev = KeyEvent(kind: Tab)
    elif c == '\r':
      continue
    else:
      ev = KeyEvent(kind: Text, text: $c)
    for name in s.sendKey(ev): result.incl name

# --------------------------------------------------------------- pointer

proc bounds*(s: UiSim; id: WidgetId): Rect =
  ## The resolved bounds of id; raises when it has none.
  let got = s.ui.gui.widgetBounds(id)
  if got.isNone:
    raise newException(ValueError, "sim: no bounds for widget")
  result = got.get

proc moveTo*(s: UiSim; point: Vec2): HashSet[string] =
  ## Moves the pointer to point for one frame.
  s.pointer = point
  result = s.frame(WidgetInput(pointer: point))

proc clickAt*(s: UiSim; point: Vec2): HashSet[string] =
  ## Presses and releases at point (two frames, like a real click:
  ## press with the button held, then a pointer-only frame).
  s.pointer = point
  result = s.frame(WidgetInput(pointer: point, pressed: some(point),
    held: true))
  for name in s.idle(): result.incl name
  for name in s.settle(): result.incl name

proc click*(s: UiSim; id: WidgetId): HashSet[string] =
  ## Clicks the centre of widget id.
  let b = s.bounds(id)
  result = s.clickAt(b.xy + b.wh * 0.5'f32)

proc drag*(s: UiSim; fromPoint, toPoint: Vec2; steps = 4): HashSet[string] =
  ## Presses at fromPoint, moves to toPoint in steps held frames,
  ## then releases.
  discard s.moveTo(fromPoint)
  result = s.frame(WidgetInput(pointer: fromPoint,
    pressed: some(fromPoint), held: true))
  for i in 1 .. steps:
    let t = i.float32 / max(1, steps).float32
    let point = fromPoint + (toPoint - fromPoint) * t
    s.pointer = point
    for name in s.frame(WidgetInput(pointer: point, held: true)):
      result.incl name
  for name in s.idle(): result.incl name
  for name in s.settle(): result.incl name

proc wheel*(s: UiSim; delta: Vec2; atPoint: Vec2): HashSet[string] =
  ## Turns the wheel by delta with the pointer at atPoint.
  s.pointer = atPoint
  result = s.frame(WidgetInput(pointer: atPoint, wheel: delta))
  for name in s.settle(): result.incl name

proc wheel*(s: UiSim; delta: Vec2): HashSet[string] =
  ## Turns the wheel by delta at the current pointer position.
  result = s.wheel(delta, s.pointer)

proc focused*(s: UiSim): WidgetId =
  ## The currently focused widget, if any.
  result = s.ui.gui.focusedId()