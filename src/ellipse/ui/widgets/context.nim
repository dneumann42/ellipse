## Shared state for immediate-mode controls, scoped to one UI surface.

import std/[algorithm, hashes, macros, monotimes, options, tables, times, unicode]
import bumpy, chroma
import ../[gui, watched]
import ./font
import ../../input/[keyevents, keys, keyboard]
export gui, font, options, keyevents, keys, keyboard

type
  WidgetNode* = LayoutNode[WidgetId]

  SyntaxPalette* = object
    ## Optional per-capture syntax colors for tree editors. A zero color
    ## means "use the built-in default" (see captureColor in treeEditor),
    ## so themes predating this field keep working; heading/comment fall
    ## back to the theme's accent/muted.
    string*, number*, constant*, keyword*, property*, function*, variable*,
      typ*, comment*, heading*, punctuation*, operator*: chroma.Color

  WidgetTheme* = object
    background*, panel*, field*, border*, text*, muted*, accent*, onAccent*, danger*: chroma.Color
    syntax*: SyntaxPalette

  InteractionState* = object
    hovered*, hoverEntered*, hoverLeft*: bool
    pressedNow*, releasedNow*, heldInside*: bool
    focused*, gainedFocus*, lostFocus*, activated*: bool

  PointerButton* = enum
    pbNone = 0
    pbLeft = 1
    pbMiddle = 2
    pbRight = 3
    pbOther = 4

  WidgetInput* = object
    pointer*: Vec2
    pressed*: Option[Vec2]
    pointerReleased*: Option[Vec2]
    pressedButton*: PointerButton ## button that went down this frame
    releasedButton*: PointerButton ## button that went up this frame
    held*: bool ## left button held; pressed/pointerReleased track left only
    middleHeld*: bool ## middle button held, tracked separately from held
    wheel*: Vec2
    keys*: seq[KeyEvent]       ## key-downs this frame; text rides along as Text
    released*: seq[KeyEvent]

  EditState* = object
    active*: bool
    original*, kill*: string
    caret*, anchor*, scroll*: int
    cachedText*: string
    cachedRunes*: seq[Rune]
    cachedLines*: seq[string]
    cachedLineRunes*: seq[seq[Rune]]
    lineStarts*: seq[int]
    cacheValid*: bool
    linesValid*: bool
    caretPos*: Animated[Vec2]        ## animated caret position (field-local px)
    caretGrow*: Animated[float32]    ## animated caret size, 0..1 (overshoots)
    caretAnimInit*: bool
    cacheSampleHead*: char
    cacheSampleMid*: char
    cacheSampleTail*: char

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
    born*: MonoTime

  TrackedInput* = object
    state: WidgetInput
    reads: set[InterestKind]

  IslandBody* = proc(ui: var WidgetUi): WidgetNode {.closure.}

  TooltipBody* = proc(ui: var WidgetUi): WidgetNode {.closure.}
    ## Lazy tooltip contents: built only while the tooltip is shown,
    ## so an arbitrary widget tree can live in a tip without paying
    ## (or registering focus/hover) while it is hidden.

  TooltipEntry* = object
    body*: TooltipBody
    since*: MonoTime  ## when the anchor was first hovered
    seq*: int         ## registration order; the last due tip wins

  AnimEntry[T] = object
    parent: WidgetId    ## owning widget, for pruning; zero = keep
    anim: Animated[T]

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
    colorAnims: Table[WidgetId, AnimEntry[chroma.Color]]
    floatAnims: Table[WidgetId, AnimEntry[float32]]
    vecAnims: Table[WidgetId, AnimEntry[Vec2]]
    rectAnims: Table[WidgetId, AnimEntry[bumpy.Rect]]
    fadeSeen: Table[WidgetId, int]
    numberValues*: Table[WidgetId, string]
    pickerHues*: Table[WidgetId, float32]
      ## Last chromatic hue (degrees) per color picker, so raising
      ## the saturation of a grey keeps the hue it had (see colorPicker).
    pointerUsed*: bool
    tabClaimed*: bool
      ## Set by a focused widget (e.g. the tree editor while its
      ## completion popup is open) to keep Tab from traversing focus;
      ## the widget clears it when it no longer claims Tab. Read in
      ## beginWidgets, so a claim takes effect from the next frame.
    menuKeysDone*: bool
    messages*: seq[MessageRequest]
    messageSerial*: int
    toasts*: seq[ToastNote]
    tips*: Table[WidgetId, TooltipEntry]
      ## Live tooltip registrations by anchor (see widgets/tooltip).
    tipSeq*: int
      ## Registration counter, so overlapping tips resolve last-wins.
    tipDelay*: Duration
      ## Hover delay before a tooltip shows; zero is instant. The GUI
      ## plugin installs `defaultTipDelay` (450ms) on load.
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

proc pressedButton*(input: var TrackedInput): PointerButton =
  input.reads.incl PressAny
  input.state.pressedButton

proc releasedButton*(input: var TrackedInput): PointerButton =
  input.reads.incl PressAny
  input.state.releasedButton

proc middleHeld*(input: var TrackedInput): bool =
  input.reads.incl HeldAny
  input.state.middleHeld

func pointerHeld*(ui: WidgetUi): bool =
  ## The raw held state, without noting a HeldAny interest — for
  ## checks that must not make their region re-run on every press
  ## (tooltip suppression while dragging).
  ui.input.state.held

proc pointerReleased*(input: var TrackedInput): Option[Vec2] =
  input.reads.incl PressAny
  input.state.pointerReleased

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
    danger: color(1, 0.51, 0.51),
    syntax: SyntaxPalette(
      string: color(0.9, 0.78, 0.42), number: color(0.55, 0.85, 0.6),
      constant: color(0.72, 0.62, 1), keyword: color(0.42, 0.74, 1),
      property: color(0.96, 0.62, 0.45), function: color(0.65, 0.78, 1),
      variable: color(0.78, 0.86, 0.96), typ: color(0.45, 0.9, 0.85),
      comment: color(0.66, 0.72, 0.81),
      punctuation: color(0.62, 0.68, 0.78), operator: color(0.85, 0.8, 0.95)))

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
  ## The window this region believes in. Inside a hosted canvas (see
  ## SceneCanvas) that is the canvas widget's rect, not the real window.
  ui.gui.runtime.note(ViewportRead)
  ui.gui.runtime.currentViewport()

proc flushReads*(ui: var WidgetUi) =
  for kind in ui.input.reads: ui.gui.runtime.note(kind)
  ui.input.reads = {}

# ------------------------------------------------------------- animation
#
# Widgets drive `Animated[T]` values through these helpers: each call
# aims the value at its target, advances it by this frame's
# speed-scaled delta, and - while it is still moving - schedules the
# building region for the next frame tick (`wakeNextFrame`), so an
# animating cursor/colour/fade repaints every frame and a settled one
# costs nothing. With animations disabled (or speed 0) values snap
# straight to their targets.

proc animDt*(ui: var WidgetUi): float32 = ui.gui.animationDt()

proc keepAnimating*(ui: var WidgetUi) =
  ui.gui.wakeNextFrame()

proc animStep*[T](ui: var WidgetUi; a: var Animated[T]; target: T): T =
  ## One frame of `a` toward `target`; returns the current value.
  if not ui.gui.animationsEnabled():
    a.snapTo(target)
    return a.value
  a.setTarget(target)
  if a.update(ui.animDt()):
    ui.keepAnimating()
  a.value

proc animColor*(ui: var WidgetUi; key: WidgetId; target: chroma.Color;
                rate = 20'f32; parent = WidgetId()): chroma.Color =
  ## `target` colour damped from wherever this key's colour is now -
  ## the hover/focus/highlight lerp. `parent` is the owning widget,
  ## used only to forget the entry once that widget is gone.
  var entry = ui.colorAnims.getOrDefault(key)
  if not entry.anim.initialized:
    entry = AnimEntry[chroma.Color](parent: parent,
      anim: initAnimated(target, amDamp, rate = rate, epsilon = 0.002'f32))
  result = ui.animStep(entry.anim, target)
  ui.colorAnims[key] = entry

proc animFloat*(ui: var WidgetUi; key: WidgetId; target: float32;
                mode = amSpring; curve = EaseOutCubic;
                duration = 0.25'f32; rate = 20'f32;
                stiffness = 180'f32; damping = 16'f32;
                epsilon = 0.01'f32; parent = WidgetId()): float32 =
  var entry = ui.floatAnims.getOrDefault(key)
  if not entry.anim.initialized:
    entry = AnimEntry[float32](parent: parent,
      anim: initAnimated(target, mode, curve = curve, duration = duration,
        rate = rate, stiffness = stiffness, damping = damping,
        epsilon = epsilon))
  result = ui.animStep(entry.anim, target)
  ui.floatAnims[key] = entry

proc animVec2*(ui: var WidgetUi; key: WidgetId; target: Vec2;
               mode = amDamp; rate = 20'f32; stiffness = 180'f32;
               damping = 16'f32; parent = WidgetId()): Vec2 =
  var entry = ui.vecAnims.getOrDefault(key)
  if not entry.anim.initialized:
    entry = AnimEntry[Vec2](parent: parent,
      anim: initAnimated(target, mode, rate = rate,
        stiffness = stiffness, damping = damping))
  result = ui.animStep(entry.anim, target)
  ui.vecAnims[key] = entry

proc animRect*(ui: var WidgetUi; key: WidgetId; target: bumpy.Rect;
               mode = amSpring; stiffness = 260'f32; damping = 32'f32;
               rate = 20'f32; parent = WidgetId()): bumpy.Rect =
  var entry = ui.rectAnims.getOrDefault(key)
  if not entry.anim.initialized:
    entry = AnimEntry[bumpy.Rect](parent: parent,
      anim: initAnimated(target, mode, stiffness = stiffness,
        damping = damping, rate = rate))
  result = ui.animStep(entry.anim, target)
  ui.rectAnims[key] = entry

proc fadeIn*(ui: var WidgetUi; key: WidgetId; duration = 0.18'f32;
             curve = EaseOutCubic): float32 =
  ## 0 when `key` first appears, easing to 1 over `duration` - the
  ## entry fade for popovers, modals and toasts. Call every frame
  ## while the thing is shown; the entry is forgotten only after a
  ## long stretch of frames without it, so a reappearance much
  ## later fades in again (a settled fade never restarts).
  var entry = ui.floatAnims.getOrDefault(key)
  if not entry.anim.initialized:
    entry = AnimEntry[float32](anim: initAnimated(0'f32, amTween,
      curve = curve, duration = duration, epsilon = 0.001'f32))
    entry.anim.setTarget(1'f32)
  result = ui.animStep(entry.anim, 1'f32)
  ui.floatAnims[key] = entry
  ui.fadeSeen[key] = ui.gui.frameIndex

proc pruneAnimTable[T](ui: var WidgetUi;
                       table: var Table[WidgetId, AnimEntry[T]]) =
  var dead: seq[WidgetId]
  for key, entry in table:
    let p = entry.parent
    if p != WidgetId() and not ui.gui.runtime.isLive(p) and
        ui.gui.widgetBounds(p).isNone:
      dead.add key
  for key in dead:
    table.del(key)

proc pruneAnims(ui: var WidgetUi) =
  ui.pruneAnimTable(ui.colorAnims)
  ui.pruneAnimTable(ui.floatAnims)
  ui.pruneAnimTable(ui.vecAnims)
  ui.pruneAnimTable(ui.rectAnims)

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
    held: input.held or input.middleHeld, wheel: input.wheel != vec2(0, 0),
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
  ui.pruneAnims()
  let animFrame = ui.gui.frameIndex
  var deadFades: seq[WidgetId]
  for key, seen in ui.fadeSeen:
    # Long window on purpose: a settled fade must survive its owner
    # region sitting idle, or it would visibly re-fade on next run.
    if seen < animFrame - 3600:
      deadFades.add key
  for key in deadFades:
    ui.fadeSeen.del(key)
    ui.floatAnims.del(key)
  let focusBefore = ui.gui.focusedId
  if not input.held: ui.draggingState = WidgetId()
  if input.pressed.isSome and visible.contains(input.pressed.get):
    let point = input.pressed.get
    ui.gui.focusPress(point.x, point.y)
  for key in input.keys:
    case key.kind
    of Tab:
      if not key.ctrl and not key.alt and not ui.tabClaimed:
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
      held: input.held or input.middleHeld, wheel: input.wheel != vec2(0, 0),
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
  ## Consults the per-frame interaction cache first: an Interactive
  ## widget (Button) has already sampled this id via `interactionOf`
  ## and consumed the press (`pointerUsed`), so a direct `clicked`
  ## re-check would wrongly report false. Checking the cache keeps
  ## `Button(...); if ui.activated(id): ...` working.
  if ui.interactionCache.hasKey(id):
    return ui.interactionCache[id].activated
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
  ## Fill colour lerped between field/border/accent by hover and
  ## selection, so controls tint smoothly instead of snapping.
  let target = if selected: ui.theme.accent
               elif ui.over(id, ui.input.state.pointer): ui.theme.border
               else: ui.theme.field
  ui.animColor(widgetId(id.widgetIdLabel & "/fill"), target, parent = id)

proc controlBorder*(ui: var WidgetUi; id: WidgetId): chroma.Color =
  ## Border colour lerped toward the accent while focused.
  let target = if ui.focused(id): ui.theme.accent else: ui.theme.border
  ui.animColor(widgetId(id.widgetIdLabel & "/border"), target, parent = id)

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
