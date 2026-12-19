## headless sim: each send runs whole frames through the real runtime
## (beginWidgets + build + resolveOnly), settling after, so focus,
## caching and reruns behave like the app. keys in Emacs notation:
##
##   sim.click(id); sim.sendKeys("C-a M-f C-M-d RET"); sim.typeText("echo 1")
##
## sendKeys splits on spaces; longer bare tokens type char by char, so
## use typeText for text with spaces. sendBatch = several keys in one frame.

import std/[options, sets, strutils]
import ./widgets/context
export context, options

type
  SimDraw* = proc(): WidgetNode {.closure.}

  UiSim* = ref object
    ui*: WidgetUi
    viewport*: Rect
    visible*: Rect
    draw*: SimDraw
    pointer*: Vec2          ## last simulated pointer position
    lastRan*: HashSet[string]
      ## widgets that ran last frame; ancestor pass-through excluded

proc newUiSim*(draw: SimDraw; viewport = rect(0, 0, 1280, 720)): UiSim =
  ## debug on, so lastRan names what ran
  result = UiSim(viewport: viewport, visible: viewport, draw: draw,
    pointer: vec2(-1, -1))
  result.ui = newWidgetUi()
  result.ui.gui.debug = true

proc collectRan(s: UiSim): HashSet[string] =
  result = initHashSet[string]()
  for flash in s.ui.gui.runtime.flashes:
    if flash.reason != Descendant:
      result.incl flash.name

proc frame*(s: UiSim; input: WidgetInput): HashSet[string] =
  s.ui.gui.runtime.flashes.setLen(0)
  s.ui.beginWidgets(s.viewport, s.visible, input)
  let tree = s.ui.build:
    s.draw()
  s.ui.gui.resolveOnly(tree)
  result = s.collectRan()
  s.lastRan = result

proc idle*(s: UiSim): HashSet[string] =
  result = s.frame(WidgetInput(pointer: s.pointer))

proc settle*(s: UiSim; maxFrames = 8): HashSet[string] =
  ## idle while the runtime wants more frames (watched writes, handlers), capped
  result = initHashSet[string]()
  for _ in 0 ..< maxFrames:
    if not s.ui.gui.frameWanted(): break
    for name in s.idle(): result.incl name

proc sendBatch*(s: UiSim; evs: openArray[KeyEvent]): HashSet[string] =
  ## all in one frame, then settles (sendKey does one per frame)
  result = s.frame(WidgetInput(pointer: s.pointer, keys: @evs))
  for name in s.settle(): result.incl name

proc sendKey*(s: UiSim; ev: KeyEvent): HashSet[string] =
  result = s.sendBatch([ev])

proc sendRelease*(s: UiSim; ev: KeyEvent): HashSet[string] =
  result = s.frame(WidgetInput(pointer: s.pointer, released: @[ev]))
  for name in s.settle(): result.incl name

proc namedKind(name: string): KeyEventKind =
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
  ## raises on a bad spec. plain char = Text as typed (case kept);
  ## with C/M = Letter chord, unshifted char — same shape the SDL
  ## translator produces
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
    # SDL reports unshifted char + shift flag (M-< is shift+comma on a US board)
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
  for token in spec.splitWhitespace():
    if isTextToken(token):
      for c in token:
        result.add KeyEvent(kind: Text, text: $c)
    else:
      result.add parseEmacsKey(token)

proc sendKey*(s: UiSim; spec: string): HashSet[string] =
  result = s.sendKey(parseEmacsKey(spec))

proc sendKeys*(s: UiSim; spec: string): HashSet[string] =
  result = initHashSet[string]()
  for ev in parseEmacsKeys(spec):
    for name in s.sendKey(ev): result.incl name

proc typeText*(s: UiSim; text: string): HashSet[string] =
  ## one frame per char, matching SDL: newline=Enter, tab=Tab, else Text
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

proc bounds*(s: UiSim; id: WidgetId): Rect =
  ## raises if id has no bounds
  let got = s.ui.gui.widgetBounds(id)
  if got.isNone:
    raise newException(ValueError, "sim: no bounds for widget")
  result = got.get

proc moveTo*(s: UiSim; point: Vec2): HashSet[string] =
  s.pointer = point
  result = s.frame(WidgetInput(pointer: point))

proc clickAt*(s: UiSim; point: Vec2): HashSet[string] =
  ## press frame (held) then release — two frames, like a real click
  s.pointer = point
  result = s.frame(WidgetInput(pointer: point, pressed: some(point),
    held: true))
  for name in s.idle(): result.incl name
  for name in s.settle(): result.incl name

proc click*(s: UiSim; id: WidgetId): HashSet[string] =
  let b = s.bounds(id)
  result = s.clickAt(b.xy + b.wh * 0.5'f32)

proc drag*(s: UiSim; fromPoint, toPoint: Vec2; steps = 4): HashSet[string] =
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
  s.pointer = atPoint
  result = s.frame(WidgetInput(pointer: atPoint, wheel: delta))
  for name in s.settle(): result.incl name

proc wheel*(s: UiSim; delta: Vec2): HashSet[string] =
  result = s.wheel(delta, s.pointer)

proc focused*(s: UiSim): WidgetId =
  result = s.ui.gui.focusedId()

proc cursor*(s: UiSim): CursorKind =
  ## cursor a host would show at the simulated pointer: drag-capture
  ## cursor while held, else the runtime's hit-tested declaration
  let held = s.ui.dragCursorHeld()
  if held.isSome: held.get else: s.ui.gui.runtime.cursorAt(s.pointer)