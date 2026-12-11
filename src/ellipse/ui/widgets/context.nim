## Shared state for immediate-mode controls, scoped to one UI surface.

import std/[algorithm, hashes, macros, monotimes, options, tables]
import bumpy, chroma
import ../[gui, watched]
import ./font
import ../../input/[keyevents, keys, keyboard]
export gui, font, options, keyevents, keys, keyboard

type
  WidgetNode* = LayoutNode[WidgetId]

  WidgetTheme* = object
    background*, panel*, field*, border*, text*, muted*, accent*, onAccent*, danger*: chroma.Color

  InteractionState* = object
    hovered*, hoverEntered*, hoverLeft*: bool
    pressedNow*, releasedNow*, heldInside*: bool
    focused*, gainedFocus*, lostFocus*, activated*: bool

  WidgetInput* = object
    pointer*: Vec2
    pressed*: Option[Vec2]
    pointerReleased*: Option[Vec2]
    held*: bool
    wheel*: Vec2
    keys*: seq[KeyEvent]       ## key-downs this frame; text rides along as Text
    released*: seq[KeyEvent]

  EditState* = object
    active*: bool
    original*, kill*: string
    caret*, anchor*, scroll*: int

  DialogPlacement* = object
    dx*, dy*: float32
    full*, dragging*: bool
    grabX*, grabY*, grabDx*, grabDy*: float32

  MessageRequest* = object
    ## One queued `messageBox` (alert, confirm, ask, prompt).
    serial*: int
    title*, message*, detail*: string
    buttons*: seq[string]
    default*, cancelIndex*: int
    input*: bool
    text*, placeholder*: string
    onDone*: proc (index: int; text: string) {.closure.}
    answered*: bool
    answer*: int
    fresh*: bool

  ToastNote* = object
    message*: string
    until*: MonoTime

  TrackedInput* = object
    state: WidgetInput
    reads: set[InterestKind]

  IslandBody* = proc(ui: var WidgetUi): WidgetNode {.closure.}

  WidgetUi* = object
    gui*: Gui
    font*: WidgetFont
    theme*: WidgetTheme
    visible*: bumpy.Rect
    input*: TrackedInput
    islands*: Table[WidgetId, IslandBody]
    popupState, draggingState, subMenuState: WidgetId
    prevInteraction: Table[WidgetId, InteractionState]
    interactionCache: Table[WidgetId, InteractionState]
    pressCapture: WidgetId
    menuCursorState, menuItemsState: int
    menuBarState: seq[WidgetId]
    dialogsState: Table[WidgetId, DialogPlacement]
    edits*: Table[WidgetId, EditState]
    numberValues*: Table[WidgetId, string]
    pointerUsed*: bool
    menuKeysDone*: bool
    messages*: seq[MessageRequest]
    messageSerial*: int
    toasts*: seq[ToastNote]
    routed: bool
    seen: bool
    lastTheme: WidgetTheme
    lastVisible: bumpy.Rect

  ContextField = enum
    PopupField, DraggingField, SubMenuField, MenuCursorField, MenuItemsField,
    DialogsField, MenuBarField

proc pointer*(input: var TrackedInput): Vec2 =
  input.reads.incl PointerArea
  input.state.pointer

proc pressed*(input: var TrackedInput): Option[Vec2] =
  input.reads.incl PressAny
  input.state.pressed

proc held*(input: var TrackedInput): bool =
  input.reads.incl HeldAny
  input.state.held

proc wheel*(input: var TrackedInput): Vec2 =
  input.reads.incl WheelArea
  input.state.wheel

proc `wheel=`*(input: var TrackedInput; value: Vec2) =
  input.state.wheel = value

proc keys*(input: var TrackedInput): seq[KeyEvent] =
  input.reads.incl KeysAny
  input.state.keys

proc `keys=`*(input: var TrackedInput; value: seq[KeyEvent]) =
  input.state.keys = value

proc released*(input: var TrackedInput): seq[KeyEvent] =
  input.reads.incl KeysAny
  input.state.released

proc text*(input: var TrackedInput): string =
  input.reads.incl TextAny
  for ev in input.state.keys:
    if ev.kind == Text: result.add ev.text

template field(name, backing: untyped; T: typedesc; which: ContextField) =
  proc name*(ui: var WidgetUi): T =
    ui.gui.runtime.note(ContextRead, WidgetId(), ord(which))
    ui.backing
  proc `name=`*(ui: var WidgetUi; value: T) =
    ui.gui.runtime.note(ContextRead, WidgetId(), ord(which))
    if ui.backing != value:
      ui.backing = value
      ui.gui.runtime.contextWrite(ord(which))

field(popup, popupState, WidgetId, PopupField)
field(dragging, draggingState, WidgetId, DraggingField)
field(subMenu, subMenuState, WidgetId, SubMenuField)
field(menuCursor, menuCursorState, int, MenuCursorField)
field(menuItems, menuItemsState, int, MenuItemsField)

proc dialogs*(ui: var WidgetUi): var Table[WidgetId, DialogPlacement] =
  ui.gui.runtime.note(ContextRead, WidgetId(), ord(DialogsField))
  ui.dialogsState

proc menuBar*(ui: var WidgetUi): var seq[WidgetId] =
  ui.gui.runtime.note(ContextRead, WidgetId(), ord(MenuBarField))
  ui.menuBarState

proc menuBarLast*(ui: var WidgetUi): seq[WidgetId] =
  ui.gui.runtime.note(ContextRead, WidgetId(), ord(MenuBarField))
  var placed: seq[(float32, WidgetId)]
  for id in ui.menuBarState:
    let bounds = ui.gui.widgetBounds(id)
    if bounds.isSome: placed.add (bounds.get.x, id)
  placed.sort(proc(a, b: (float32, WidgetId)): int = cmp(a[0], b[0]))
  for entry in placed: result.add entry[1]

func darkWidgets*(): WidgetTheme =
  WidgetTheme(background: color(0.07, 0.09, 0.13), panel: color(0.11, 0.14, 0.20),
    field: color(0.16, 0.20, 0.28), border: color(0.24, 0.30, 0.39),
    text: color(0.93, 0.95, 0.98), muted: color(0.66, 0.72, 0.81),
    accent: color(0.36, 0.69, 1), onAccent: color(0.04, 0.11, 0.18),
    danger: color(1, 0.51, 0.51))

func contains*(area: bumpy.Rect; point: Vec2): bool =
  point.x >= area.x and point.x < area.x + area.w and
    point.y >= area.y and point.y < area.y + area.h

proc noteFocusStop*(ui: var WidgetUi; id: WidgetId) =
  ui.gui.runtime.note(PressBox, id)
  ui.gui.runtime.note(FocusBox, id)

proc focused*(ui: var WidgetUi; id: WidgetId): bool =
  ui.gui.runtime.note(FocusBox, id)
  focused(id)

proc viewport*(ui: var WidgetUi): Rect =
  ui.gui.runtime.note(ViewportRead)
  ui.gui.runtime.layout.viewport

proc flushReads*(ui: var WidgetUi) =
  for kind in ui.input.reads: ui.gui.runtime.note(kind)
  ui.input.reads = {}

proc watchCell*[T](ui: var WidgetUi; cell: Watched[T]) =
  cell.subscribe(ui.gui.runtime.signal, ui.gui.runtime.currentRegion)

macro watch*(ui: untyped; cells: varargs[untyped]): untyped =
  result = newStmtList()
  for cell in cells:
    result.add newCall(bindSym"watchCell", ui, cell)

proc runIslands(ui: var WidgetUi) =
  for id in ui.gui.runtime.soloIslands():
    let body = ui.islands.getOrDefault(id)
    if body == nil: continue
    ui.flushReads()
    let entry = ui.gui.runtime.beginSolo(id)
    if not entry.run: continue
    var content: WidgetNode
    var done = false
    try:
      content = ui.gui.build:
        body(ui)
      done = true
    finally:
      ui.flushReads()
      if not done: ui.gui.runtime.abortSolo(entry)
    ui.gui.runtime.endSolo(entry, content)
  var gone: seq[WidgetId]
  for id in ui.islands.keys:
    if not ui.gui.runtime.isLive(id): gone.add id
  for id in gone: ui.islands.del(id)

func hasText(input: WidgetInput): bool =
  for ev in input.keys:
    if ev.kind == Text and ev.text.len > 0: return true

proc routeInput*(ui: var WidgetUi; input: WidgetInput) =
  ui.gui.runtime.route(RouteInput(pointer: input.pointer, pressed: input.pressed,
    pointerReleased: input.pointerReleased,
    held: input.held, wheel: input.wheel != vec2(0, 0),
    keys: input.keys.len + input.released.len,
    text: input.hasText, focusBefore: ui.gui.focusedId))
  ui.routed = true

proc beginWidgets*(ui: var WidgetUi; viewport, visible: bumpy.Rect; input: WidgetInput) =
  ui.gui.beginFrame(viewport)
  ui.visible = visible
  ui.input.state = input
  ui.interactionCache.clear()
  ui.input.reads = {}
  ui.pointerUsed = false
  ui.menuKeysDone = false
  var kept: seq[WidgetId]
  for id in ui.menuBarState:
    if ui.gui.widgetBounds(id).isSome: kept.add id
  ui.menuBarState = kept
  var stale: seq[WidgetId]
  for id in ui.prevInteraction.keys:
    if not ui.gui.runtime.isLive(id) and ui.gui.widgetBounds(id).isNone:
      stale.add id
  for id in stale:
    ui.prevInteraction.del(id)
    if ui.pressCapture == id: ui.pressCapture = WidgetId()
  let focusBefore = ui.gui.focusedId
  if not input.held: ui.draggingState = WidgetId()
  if input.pressed.isSome and visible.contains(input.pressed.get):
    let point = input.pressed.get
    ui.gui.focusPress(point.x, point.y)
  for key in input.keys:
    case key.kind
    of Tab:
      if not key.ctrl and not key.alt:
        ui.gui.applyFocusInput([if key.shift: FocusPrevious else: FocusNext])
    of Enter:
      ui.gui.applyFocusInput([FocusActivate])
    of Text:
      if key.text == " ": ui.gui.applyFocusInput([FocusActivate])
    else: discard
  if ui.routed:
    ui.gui.runtime.routeFocus(focusBefore, ui.gui.focusedId)
  else:
    ui.gui.runtime.route(RouteInput(pointer: input.pointer, pressed: input.pressed,
      pointerReleased: input.pointerReleased,
      held: input.held, wheel: input.wheel != vec2(0, 0),
      keys: input.keys.len + input.released.len,
      text: input.hasText, focusBefore: focusBefore))
  ui.routed = false
  if ui.seen and ui.theme != ui.lastTheme:
    ui.gui.invalidateAll()
    ui.gui.damageAll()
  ui.seen = true
  ui.lastTheme = ui.theme
  ui.lastVisible = ui.visible
  ui.runIslands()

func covers(ui: WidgetUi; id: WidgetId; point: Vec2): bool =
  let bounds = ui.gui.widgetBounds(id)
  bounds.isSome and ui.visible.contains(point) and bounds.get.contains(point) and
    not ui.gui.occluded(id, point)

proc over*(ui: var WidgetUi; id: WidgetId; point: Vec2): bool =
  ui.gui.runtime.note(HoverBox, id)
  let bounds = ui.gui.widgetBounds(id)
  bounds.isSome and ui.visible.contains(point) and bounds.get.contains(point) and
    not ui.gui.occluded(id, point)

proc hovered*(ui: var WidgetUi; id: WidgetId): bool =
  ui.over(id, ui.input.state.pointer)

proc clicked*(ui: var WidgetUi; id: WidgetId): bool =
  ui.gui.runtime.note(PressBox, id)
  if not ui.pointerUsed and ui.input.state.pressed.isSome and
      ui.covers(id, ui.input.state.pressed.get):
    ui.pointerUsed = true
    return true

proc activated*(ui: var WidgetUi; id: WidgetId): bool =
  ui.clicked(id) or keyActivated(id)

proc interactionOf*(ui: var WidgetUi; id: WidgetId; enabled = true): InteractionState =
  if ui.interactionCache.hasKey(id):
    result = ui.interactionCache[id]
  else:
    let overNow = ui.over(id, ui.input.state.pointer)
    let focNow = ui.focused(id)
    let prev = ui.prevInteraction.getOrDefault(id)
    if not enabled:
      if ui.input.state.pointerReleased.isSome and ui.pressCapture == id:
        ui.pressCapture = WidgetId()
    else:
      result.hovered = overNow
      result.focused = focNow
      result.pressedNow = ui.clicked(id)
      if result.pressedNow: ui.pressCapture = id
      result.activated = result.pressedNow or keyActivated(id)
      if ui.input.state.pointerReleased.isSome:
        ui.gui.runtime.note(PressBox, id)
        if ui.pressCapture == id:
          result.releasedNow = true
          ui.pressCapture = WidgetId()
      if ui.pressCapture == id:
        ui.gui.runtime.note(HeldAny)
      result.heldInside = ui.pressCapture == id and result.hovered
      result.hoverEntered = result.hovered and not prev.hovered
      result.hoverLeft = prev.hovered and not result.hovered
      result.gainedFocus = gainedFocus(id)
      result.lostFocus = prev.focused and not result.focused
    ui.prevInteraction[id] = result
    ui.interactionCache[id] = result

func hasKey*(input: WidgetInput; kind: KeyEventKind): bool =
  for stroke in input.keys:
    if stroke.kind == kind: return true

proc hasKey*(input: var TrackedInput; kind: KeyEventKind): bool =
  input.reads.incl KeysAny
  input.state.hasKey(kind)

proc pressed*(input: var TrackedInput; chord: string): bool =
  input.reads.incl KeysAny
  let c = parseChord(chord)
  for ev in input.state.keys:
    if matches(ev, c): return true

proc pressed*(ui: var WidgetUi; chord: string): bool =
  ui.input.pressed(chord)

proc released*(input: var TrackedInput; chord: string): bool =
  input.reads.incl KeysAny
  let c = parseChord(chord)
  for ev in input.state.released:
    if matches(ev, c): return true

proc released*(ui: var WidgetUi; chord: string): bool =
  ui.input.released(chord)

func fill*(ink: chroma.Color; radius = 6'f32; area = DrawArea()): DrawCommand =
  PaintRoundedRect(roundedFill: ink, radius: radius, area: area)

func outline*(ink: chroma.Color; area = insetArea(0.5, 0.5, 0.5, 0.5)): DrawCommand =
  OutlineRoundedRect(roundedStroke: ink, cornerRadius: 6, area: area)

proc textPaint*(ui: WidgetUi; label: string; size: float32; ink: chroma.Color;
                area = insetArea(10, 0, 10, 0)): DrawCommand =
  let font = ui.font
  CustomDraw(area: area, signature: hash((label, size, ink.r, ink.g, ink.b, ink.a)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect;
                                   options: DrawOptions) =
    font.drawWidgetText(artist, label, bounds, size, ink))

proc controlFill*(ui: var WidgetUi; id: WidgetId; selected: bool): chroma.Color =
  if selected: ui.theme.accent
  elif ui.over(id, ui.input.state.pointer): ui.theme.border
  else: ui.theme.field

proc controlBorder*(ui: var WidgetUi; id: WidgetId): chroma.Color =
  if ui.focused(id): ui.theme.accent else: ui.theme.border

func childId*(key: string; child: string): WidgetId = widgetId(key & "/" & child)

proc pressIn*(ui: var WidgetUi; id: WidgetId; area: bumpy.Rect): Option[Vec2] =
  ui.gui.runtime.note(PressBox, id)
  let press = ui.input.state.pressed
  if press.isSome and area.contains(press.get): press else: none(Vec2)

proc pressIn*(ui: var WidgetUi; id: WidgetId): Option[Vec2] =
  let bounds = ui.gui.widgetBounds(id)
  if bounds.isNone:
    ui.gui.runtime.note(PressBox, id)
    return none(Vec2)
  ui.pressIn(id, bounds.get)

proc capture*(ui: var WidgetUi; id: WidgetId) =
  ui.gui.runtime.note(HeldAny)
  if ui.draggingState != id:
    ui.draggingState = id
    ui.gui.runtime.contextWrite(ord(DraggingField))

proc capturing*(ui: var WidgetUi; id: WidgetId): Option[Vec2] =
  if ui.draggingState != id: return none(Vec2)
  ui.gui.runtime.note(HeldAny)
  if ui.input.state.held: some(ui.input.state.pointer) else: none(Vec2)

proc takeWheel*(ui: var WidgetUi; area: bumpy.Rect): Vec2 =
  ui.gui.runtime.note(WheelArea)
  let wheel = ui.input.state.wheel
  if wheel == vec2(0, 0): return
  let point = ui.input.state.pointer
  if ui.visible.contains(point) and area.contains(point):
    ui.input.state.wheel = vec2(0, 0)
    result = wheel

proc takeWheelOver*(ui: var WidgetUi; id: WidgetId): Vec2 =
  ui.gui.runtime.note(WheelBox, id)
  let wheel = ui.input.state.wheel
  if wheel == vec2(0, 0): return
  let bounds = ui.gui.widgetBounds(id)
  let point = ui.input.state.pointer
  if bounds.isSome and ui.visible.contains(point) and bounds.get.contains(point) and
      not ui.gui.occluded(id, point):
    ui.input.state.wheel = vec2(0, 0)
    result = wheel

proc pressedAt*(ui: var WidgetUi): Option[Vec2] =
  ui.gui.runtime.note(PressAny)
  if ui.pointerUsed: none(Vec2) else: ui.input.state.pressed

func inLayer*(ui: WidgetUi; key: WidgetId; point: Vec2): bool =
  let panel = ui.gui.layerPanel(key)
  panel.isSome and panel.get.contains(point)

proc takeKey*(ui: var WidgetUi; kind: KeyEventKind): bool =
  ui.gui.runtime.note(KeysAny)
  for i, stroke in ui.input.state.keys:
    if stroke.kind == kind:
      ui.input.state.keys.delete(i)
      return true
