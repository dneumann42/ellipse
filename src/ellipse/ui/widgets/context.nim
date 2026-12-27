import std/[algorithm, hashes, macros, monotimes, options, tables, times, unicode]
import bumpy, chroma
import ../[gui, watched]
import ./font
import ../overlayState
export overlayState
import ../../input/[keyevents, keys, keyboard]
export gui, font, options, keyevents, keys, keyboard

type
  WidgetNode* = LayoutNode[WidgetId]

  SyntaxPalette* = object
    ## zero color = built-in default, so old themes keep working
    string*, number*, constant*, keyword*, property*, function*, variable*,
      typ*, comment*, heading*, punctuation*, operator*: chroma.Color

  WidgetTheme* = object
    background*, panel*, field*, border*, text*, muted*, accent*, onAccent*, danger*: chroma.Color
    syntax*: SyntaxPalette

  InteractionState* = object
    hovered*, hoverEntered*, hoverLeft*: bool
    pressedNow*, releasedNow*, heldInside*: bool
    focused*, gainedFocus*, lostFocus*, activated*: bool
    depressed*: bool ## pointer is down on this widget (held, incl. the press frame)
    disabled*: bool ## not enabled: no interaction, muted paint

  WidgetState* = enum
    ## the one visual state an interactive widget is in; priority when
    ## several apply at once: disabled > depressed > focused > hovered
    Normal, Hovered, Depressed, Focused, Disabled

  PointerButton* = enum
    None = 0
    Left = 1
    Middle = 2
    Right = 3
    Other = 4

  WidgetInput* = object
    pointer*: Vec2
    pointerOutside*: bool ## last position is retained for an active grab
    pressed*: Option[Vec2]
    pointerReleased*: Option[Vec2]
    pressedButton*: PointerButton ## button that went down this frame
    releasedButton*: PointerButton ## button that went up this frame
    held*: bool ## left button held; pressed/pointerReleased track left only
    middleHeld*: bool ## middle button held, tracked separately from held
    wheel*: Vec2
    pressure*: float32 = 1.0'f32 ## stylus pressure at pointer, 0..1; mouse maintains 1.0 while pressed; a default-constructed input reads as mouse pressure
    tiltX*, tiltY*: float32 ## stylus tilt per axis, -1..1; 0 for mouse/unknown devices
    timestamp*: uint64    ## SDL timestamp (ns) of the last pointer event; 0 = unknown
    pinchScale*: float32  ## active pinch scale (>0 while a pinch is in progress); 0 = no pinch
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
    full*, dragging*, minimized*: bool
    grabX*, grabY*, grabDx*, grabDy*: float32

  MessageRequest* = object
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
    presentation*: OverlayPresentation

  ToastNote* = object
    message*: string
    until*: MonoTime
    born*: MonoTime

  TrackedInput* = object
    state: WidgetInput
    reads: set[InterestKind]

  IslandBody* = proc(): WidgetNode {.closure.}

  TipContent* = object
    ## registered tip payload; rendered only while shown
    shortcut*: string
    title*: string
    foot*: string
    case
    of Text:
      text*: string
    of Card:
      body*: string
    of Rows:
      rows*: seq[tuple[key, val: string]]
    of Custom:
      node*: WidgetNode

  HelpResolver* = proc(anchor: WidgetId): tuple[topic, title: string] {.closure.}
    ## app-installed hook: maps a tip anchor to its help topic id and
    ## title (both empty = no help footer on the tip)

  TooltipEntry* = object
    content*: TipContent
    since*: Option[MonoTime]
    owner*: WidgetId
    declaredAt*: int
    seq*: int         ## registration order; breaks ties between same-size anchors
    anchor*: WidgetId ## widget whose bounds and hover the tip tracks
    clipRect*: Rect   ## rect tips only: hit zone in window coordinates
    useRect*: bool    ## rect tip: hover means the pointer is inside clipRect
    helpTopic*: string ## app help topic for the footer link (empty = none)
    helpTitle*: string ## help topic title shown in the footer

  DockZone* = enum Left, Top, Right, Bottom, Center

  DockFloatMode* = enum Native, InApp

  DockPaneDecl* = object
    ## static declaration of one dock pane (seed data; runtime placement
    ## is owned by DockState, declarations only supply content/defaults)
    id*, title*: string
    zone*: DockZone
    size*: Length
    radius*: float32 = -1'f32 ## -1: dock default, 0: square corners
    closable*: bool = true
    floatMode*: DockFloatMode
    initiallyClosed*: bool
    body*: IslandBody

  DockPaneState* = object
    decl*: DockPaneDecl
    initialZone*: DockZone
    float*: bool ## undocked: rendered as a floating panel
    prevZone*: DockZone
    prevIndex*: int
    floatW*, floatH*: float32 ## floating panel content size (excl. chrome)
    floatX*, floatY*: float32 ## pane top-left in parent-window coords at undock
    floatAnchored*: bool ## floatX/floatY captured from a real pane rect
    floatResizing*: bool ## in-app corner-grip resize drag in flight
    floatGrabX*, floatGrabY*: float32
    floatGrabW*, floatGrabH*: float32
    full*: bool ## external fullscreen requested (helper tracks the truth)
    gen*: int ## placement generation: bumped on undock/redock/close/open/
              ## apply so the zone panel region reruns instead of replaying
              ## the segment captured before the pane left the dock

  DockClosingTab* = object
    pane*: string
    zone*: DockZone
    title*: string
    wasActive*: bool

  DockState* = object
    panes*: Table[string, DockPaneState]
    order*: Table[DockZone, seq[string]]
    active*: Table[DockZone, string]
    closed*: seq[string]
    leftW*, rightW*, topH*, bottomH*: float32
    initialSizes*: array[DockZone, float32]
    declOrder*: seq[string] ## declaration order (reset rebuilds from this)
    seeded*: bool
    dragZone*: DockZone
    dragActive*: bool
    dragStartPos*, dragStartSize*: float32
    menuFor*: string ## pane id whose redock/replace zone menu is open
    menuFresh*: bool ## menu just opened: skip outside-click close for one frame
    barDragPane*: string ## pane whose docked bar is being dragged out
    barDragX*, barDragY*: float32
    barDragArmed*: bool
    closingTabs*: seq[DockClosingTab] ## tabs animating their close
    lastCenterW*: float32 ## last measured center zone width (collapse ghost)
    tabScroll*: Table[DockZone, int] ## first visible tab index per zone
              ## (tab bar virtualization; wheel over the bar scrolls)
    tabScrollActive*: Table[DockZone, string] ## active pane the scroll
              ## offset was last adjusted for (snap only on change)
    tabDropPreview*: Rect ## full bounds for the current empty drop zone
    dropPreviewAreas*: array[DockZone, Rect] ## remembered while an overlay closes
    tabDragPane*: string ## folder tab being dragged to another zone
    tabDragFrom*: DockZone
    tabDragX*, tabDragY*: float32 ## press point of the tab drag
    tabDragArmed*: bool ## drag passed the threshold: drop targeting live
    tabDropZone*: DockZone ## current drop target while armed
    tabDropOk*: bool ## pointer is over a droppable zone rect
    pendingInvalidate*: seq[string] ## pane panels to invalidate at the end
              ## of the next renderDock (see queuePanelInvalidate)
    viewSaveOpen*: bool ## DockViewMenu save-name popover is showing
    viewSaveFresh*: bool ## save popover just opened: skip outside-close one frame
    viewSaveText*: Watched[string] ## save popover layout-name field
    viewSaveError*: string ## last save failure, shown in the popover

  WidgetUi* = ref object
    gui*: Gui
    externalOverlays*: ExternalOverlayState
    font*: WidgetFont
    codeFont*: WidgetFont ## monospace face for code-form views; nil falls
                          ## back to font (proportional) in codeText
    theme*: WidgetTheme
    visible*: bumpy.Rect
    input*: TrackedInput
    islands*: Table[WidgetId, IslandBody]
    popupState, draggingState, subMenuState: WidgetId
    prevInteraction: Table[WidgetId, InteractionState]
    interactionCache: Table[WidgetId, InteractionState]
    pressCapture: WidgetId
    clickCapture: WidgetId
    dragCursor: CursorKind
      ## cursor shown while capture() holds the pointer (dragging)
    menuCursorState, menuItemsState: int
    menuBarState: seq[WidgetId]
    dialogsState: Table[WidgetId, DialogPlacement]
    docksState: Table[WidgetId, DockState]
    edits*: Table[WidgetId, EditState]
    animations: AnimationChannels
    numberValues*: Table[WidgetId, string]
    pickerHues*: Table[WidgetId, float32]
      ## last chromatic hue per picker; a grey's hue is noise, keep the old one
    columnDrags*: Table[WidgetId, Vec2]
      ## column resize drags: (press x, width at press) per header cell
    forcedState*: Option[WidgetState]
      ## preview/testing override: while set (during a build; cleared by
      ## beginWidgets) every widget sampled through the interaction
      ## helpers reports this state and nothing fires. WidgetState.Normal means
      ## no override (real hover/press behave normally). the gallery's
      ## controls page uses it to show all states from one combobox
    pointerUsed*: bool
    tabClaimed*: bool
      ## focused widget claims Tab (e.g. completion open); read in
      ## beginWidgets, so a claim only takes effect from the next frame
    menuKeysDone*: bool
    messages*: seq[MessageRequest]
    messageSerial*: int
    toasts*: seq[ToastNote]
    tips*: Table[WidgetId, TooltipEntry]
    tipSeq*: int
      ## Registration counter, so overlapping tips resolve last-wins.
    tipDelay*: Duration
      ## 0 = instant; plugin installs 450ms
    helpResolver*: HelpResolver
      ## app-installed: tip anchor -> (help topic, title) for the footer
    lastTipAnchor*: WidgetId
      ## anchor of the tip currently hovered or focused, even before due
    tipWinnerKey*: WidgetId
      ## table key of the last shown tip, for panel-hover retention
    popupRegion*: WidgetId
      ## PopupLayer's own region id, recorded by its body so new tip
      ## registrations can dirty it (its id is auto-generated)
    helpRequestState: string
    routed: bool
    seen: bool
    lastTheme: WidgetTheme
    lastVisible: bumpy.Rect

  ContextField = enum
    PopupField, DraggingField, SubMenuField, MenuCursorField, MenuItemsField,
    DialogsField, MenuBarField, DocksField, HelpRequestField

proc newWidgetUi*(): WidgetUi =
  new(result)

## Ambient WidgetUi: one per thread, set by `ui.build` (or pushActiveUi
## for hosts that drive frames manually). Widget calls and ambient
## accessors resolve through it, so `ui` never threads through widget
## signatures. Threadvar = per-thread isolation; nesting restores the
## previous ref. The owning var must outlive the frame (beginWidgets
## refreshes nothing here: the ref is the identity, never copied).
var activeUi {.threadvar.}: WidgetUi

proc currentUi*(): var WidgetUi =
  if activeUi.isNil:
    raise newException(ValueError, "no active WidgetUi: widgets must be " &
      "called inside `ui.build:` (or pushActiveUi in a host frame)")
  result = activeUi

proc pushActiveUi*(ui: WidgetUi): WidgetUi =
  ## returns previous ambient ui; pair with popActiveUi(prev)
  result = activeUi
  activeUi = ui

proc popActiveUi*(prev: WidgetUi) =
  activeUi = prev

template build*(ui: var WidgetUi; body: untyped): untyped =
  ## `ui.build:` = push ambient ui + gui.build for one root node.
  block:
    let prevUi = activeUi
    activeUi = ui
    try:
      ui.gui.build(body)
    finally:
      activeUi = prevUi

# ambient field accessors: `ui.theme` -> `theme`, `ui.visible` -> `visible`
template theme*(): var WidgetTheme = currentUi().theme
template codeFont*(): var WidgetFont = currentUi().codeFont
template visible*(): var bumpy.Rect = currentUi().visible
template input*(): var TrackedInput = currentUi().input
template edits*(): var Table[WidgetId, EditState] = currentUi().edits
template numberValues*(): var Table[WidgetId, string] =
  currentUi().numberValues
template pickerHues*(): var Table[WidgetId, float32] = currentUi().pickerHues
template columnDrags*(): var Table[WidgetId, Vec2] = currentUi().columnDrags
template forcedState*(): var Option[WidgetState] = currentUi().forcedState
template pointerUsed*(): var bool = currentUi().pointerUsed
template tabClaimed*(): var bool = currentUi().tabClaimed
template menuKeysDone*(): var bool = currentUi().menuKeysDone
template messages*(): var seq[MessageRequest] = currentUi().messages
template messageSerial*(): var int = currentUi().messageSerial
template toasts*(): var seq[ToastNote] = currentUi().toasts
template tips*(): var Table[WidgetId, TooltipEntry] = currentUi().tips
template tipSeq*(): var int = currentUi().tipSeq
template tipDelay*(): var Duration = currentUi().tipDelay
template islands*(): var Table[WidgetId, IslandBody] = currentUi().islands
template externalOverlays*(): var ExternalOverlayState =
  currentUi().externalOverlays
template rt*(): var Runtime = currentUi().gui.runtime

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
  ## raw held, but doesn't note HeldAny — use where that interest
  ## would rerun the region on every press (tooltip suppression)
  ui.input.state.held

proc inputSnapshot*(ui: var WidgetUi): WidgetInput {.inline.} =
  ## raw input state, noting no interest: bridge code (the streaming
  ## remote view) reads this in the parent region and notes the kinds
  ## it consumes there, so forwarding never invalidates the content
  ## region it feeds
  ui.input.state

proc pointerReleased*(input: var TrackedInput): Option[Vec2] =
  input.reads.incl PressAny
  input.state.pointerReleased

proc wheel*(input: var TrackedInput): Vec2 =
  input.reads.incl WheelArea
  input.state.wheel

proc `wheel=`*(input: var TrackedInput; value: Vec2) =
  input.state.wheel = value

proc pressure*(input: var TrackedInput): float32 =
  input.reads.incl PressAny
  input.state.pressure

proc tiltX*(input: var TrackedInput): float32 =
  input.reads.incl PressAny
  input.state.tiltX

proc tiltY*(input: var TrackedInput): float32 =
  input.reads.incl PressAny
  input.state.tiltY

proc timestamp*(input: var TrackedInput): uint64 =
  input.reads.incl PressAny
  input.state.timestamp

proc pinchScale*(input: var TrackedInput): float32 =
  input.reads.incl PressAny
  input.state.pinchScale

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
    case ev:
    of Text(text): result.add text
    else: discard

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
field(helpRequest, helpRequestState, string, HelpRequestField)

proc dialogs*(ui: var WidgetUi): var Table[WidgetId, DialogPlacement] =
  ui.gui.runtime.note(ContextRead, WidgetId(), ord(DialogsField))
  ui.dialogsState

proc docks*(ui: var WidgetUi): var Table[WidgetId, DockState] =
  ui.gui.runtime.note(ContextRead, WidgetId(), ord(DocksField))
  ui.docksState

proc dockChanged*(ui: var WidgetUi) =
  ui.gui.runtime.contextWrite(ord(DocksField))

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
  WidgetTheme(background: color(0.07, 0.08, 0.10), panel: color(0.10, 0.11, 0.14),
    field: color(0.135, 0.15, 0.185), border: color(0.22, 0.25, 0.30),
    text: color(0.91, 0.93, 0.96), muted: color(0.65, 0.69, 0.75),
    accent: color(0.55, 0.73, 0.98), onAccent: color(0.07, 0.11, 0.18),
    danger: color(1, 0.51, 0.51),
    syntax: SyntaxPalette(
      string: color(0.9, 0.78, 0.42), number: color(0.55, 0.85, 0.6),
      constant: color(0.72, 0.62, 1), keyword: color(0.42, 0.74, 1),
      property: color(0.96, 0.62, 0.45), function: color(0.65, 0.78, 1),
      variable: color(0.78, 0.86, 0.96), typ: color(0.45, 0.9, 0.85),
      comment: color(0.66, 0.72, 0.81),
      punctuation: color(0.62, 0.68, 0.78), operator: color(0.85, 0.8, 0.95)))

proc syntaxColor*(theme: WidgetTheme; capture: string): Color =
  ## tree-sitter capture -> theme syntax ink; zero theme entry takes the
  ## built-in dark default (heading/comment -> accent/muted), so themes
  ## w/o syntax colors still highlight. Shared by TreeEditor + code-form.
  proc pick(c: Color; fallback: Color): Color =
    if c.r == 0 and c.g == 0 and c.b == 0 and c.a == 0: fallback else: c
  let syn = theme.syntax
  case capture
  of "@string": pick(syn.string, color(0.9, 0.78, 0.42))
  of "@number": pick(syn.number, color(0.55, 0.85, 0.6))
  of "@constant": pick(syn.constant, color(0.72, 0.62, 1.0))
  of "@keyword": pick(syn.keyword, color(0.42, 0.74, 1.0))
  of "@property": pick(syn.property, color(0.96, 0.62, 0.45))
  of "@function": pick(syn.function, color(0.65, 0.78, 1.0))
  of "@variable": pick(syn.variable, color(0.78, 0.86, 0.96))
  of "@type": pick(syn.typ, color(0.45, 0.9, 0.85))
  of "@punctuation": pick(syn.punctuation, color(0.62, 0.68, 0.78))
  of "@operator": pick(syn.operator, color(0.85, 0.8, 0.95))
  of "@heading": pick(syn.heading, theme.accent)
  of "@comment": pick(syn.comment, theme.muted)
  else: theme.text

func contains*(area: bumpy.Rect; point: Vec2): bool =
  point.x >= area.x and point.x < area.x + area.w and
    point.y >= area.y and point.y < area.y + area.h

proc noteFocusStop*(ui: var WidgetUi; id: WidgetId) =
  ui.gui.runtime.note(PressBox, id)
  ui.gui.runtime.note(FocusBox, id)

proc noteCursor*(ui: var WidgetUi; id: WidgetId; kind: CursorKind) =
  ## mouse cursor over this widget's box, like CSS `cursor:` - resolved
  ## by the runtime's hit test, so it applies even on frames where this
  ## region is skipped. call unconditionally for the widget's resting
  ## state (enabled/visible); don't call when it isn't clickable
  ui.gui.runtime.note(CursorBox, id, ord(kind))

func activeForced*(ui: WidgetUi): Option[WidgetState] =
  ## the forced preview state, with WidgetState.Normal collapsed to no override
  if ui.forcedState.isSome and ui.forcedState.get != WidgetState.Normal:
    ui.forcedState
  else:
    none(WidgetState)

proc focused*(ui: var WidgetUi; id: WidgetId): bool =
  ui.gui.runtime.note(FocusBox, id)
  let forced = ui.activeForced()
  if forced.isSome: return forced.get == WidgetState.Focused
  focused(id)

proc viewport*(ui: var WidgetUi): Rect =
  ## hosted canvas: the canvas rect, not the real window
  ui.gui.runtime.note(ViewportRead)
  ui.gui.runtime.currentViewport()

proc flushReads*(ui: var WidgetUi) =
  for kind in ui.input.reads: ui.gui.runtime.note(kind)
  ui.input.reads = {}

proc animDt*(ui: var WidgetUi): float32 = ui.gui.animationDt()

proc keepAnimating*(ui: var WidgetUi) = ui.gui.wakeNextFrame()

proc animStep*[T](ui: var WidgetUi; a: var Animated[T]; target: T): T =
  if a.sampleTo(target, ui.gui.runtime.animationFrame()):
    ui.keepAnimating()
  a.value

proc animate*[T](ui: var WidgetUi; key: WidgetId; target: T;
                 transition: Transition; parent = WidgetId();
                 wakeOwner = WidgetId()): T =
  ## Each key starts at its first target, then follows subsequent targets.
  ## Sample once per frame. A parent ID ties the channel's lifetime to a widget.
  let sample = ui.animations.sample(key, parent, target, transition,
    ui.gui.runtime.animationFrame())
  if sample.moving: ui.gui.runtime.wakeNextFrame(wakeOwner)
  sample.value

const
  CaretGlide* = damp(24, epsilon = 0.25'f32, rateB = 48)
  CaretGrowIn* = spring(320, 36)

proc animateBounds*(ui: var WidgetUi; owner, anchor: WidgetId;
                    transition: Transition): Option[Rect] =
  ## Paint the returned rectangle relative to owner while moving, or paint on
  ## anchor when settled. Pass an empty anchor to reset after deselection.
  result = ui.animations.sampleBounds(owner, anchor, ui.gui.runtime.layout,
    transition, ui.gui.runtime.animationFrame())
  if result.isSome: ui.keepAnimating()

func legacyTransition(mode: AnimMode; rate, stiffness, damping: float32;
                      curve = EaseOutCubic; duration = 0.25'f32;
                      epsilon = 0.01'f32): Transition =
  case mode
  of Tween: tween(duration, curve)
  of Damp: damp(rate, epsilon)
  of Spring: spring(stiffness, damping, epsilon)

proc animColor*(ui: var WidgetUi; key: WidgetId; target: chroma.Color;
                rate = 20'f32; parent = WidgetId()): chroma.Color =
  ui.animate(key, target, damp(rate, epsilon = 0.002'f32), parent)

proc animFloat*(ui: var WidgetUi; key: WidgetId; target: float32;
                mode = AnimMode.Spring; curve = EaseOutCubic;
                duration = 0.25'f32; rate = 20'f32;
                stiffness = 180'f32; damping = 16'f32;
                epsilon = 0.01'f32; parent = WidgetId()): float32 =
  ui.animate(key, target,
    legacyTransition(mode, rate, stiffness, damping, curve, duration, epsilon), parent)

proc animVec2*(ui: var WidgetUi; key: WidgetId; target: Vec2;
               mode = AnimMode.Damp; rate = 20'f32; stiffness = 180'f32;
               damping = 16'f32; parent = WidgetId()): Vec2 =
  ui.animate(key, target, legacyTransition(mode, rate, stiffness, damping), parent)

proc animRect*(ui: var WidgetUi; key: WidgetId; target: bumpy.Rect;
               mode = AnimMode.Spring; stiffness = 260'f32; damping = 32'f32;
               rate = 20'f32; parent = WidgetId()): bumpy.Rect =
  ui.animate(key, target, legacyTransition(mode, rate, stiffness, damping), parent)

proc fadeStep(ui: var WidgetUi; key: WidgetId; target, start: float32;
              duration: float32; curve: Curve): float32 =
  let sample = ui.animations.sampleFade(key, start, target, tween(duration, curve),
    ui.gui.runtime.animationFrame(), ui.gui.frameIndex)
  if sample.moving: ui.keepAnimating()
  sample.value

proc fadeIn*(ui: var WidgetUi; key: WidgetId; duration = 0.18'f32;
             curve = EaseOutCubic): float32 =
  ## call every frame while shown. forgotten only after a long idle
  ## stretch, so a much-later reappearance fades again — a settled
  ## fade must not restart on a plain re-run
  ui.fadeStep(key, 1'f32, 0'f32, duration, curve)

proc forgetFade*(ui: var WidgetUi; key: WidgetId) =
  ui.animations.forgetFade(key)

proc dialogFade*(ui: var WidgetUi; key: WidgetId; closing: bool;
                duration = 0.14'f32; curve = EaseOutCubic): float32 =
  ## modal entrance/exit fade (key is the layer key). replays on every
  ## reopen: a layer absent in last frame's layout means the dialog was
  ## truly closed, so the settled entry is forgotten and the tween
  ## restarts. a layer present all along (open, owner region merely
  ## skipped) snaps back to open instead of replaying when its entry
  ## was pruned. closing tweens back to 0 from the current value.
  let wasPlaced = ui.gui.layerPanel(key).isSome
  if not closing and not wasPlaced:
    ui.forgetFade(key)
  let target = if closing: 0'f32 else: 1'f32
  let start = if wasPlaced or closing: 1'f32 else: 0'f32
  ui.fadeStep(key, target, start, duration, curve)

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
      content = ui.build:
        body()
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
    case ev:
    of Text(text):
      if text.len > 0: return true
    else:
      discard

proc routeInputOf(input: WidgetInput; focusBefore, surface: WidgetId): RouteInput =
  RouteInput(pointer: input.pointer, pressed: input.pressed,
    pointerReleased: input.pointerReleased,
    buttonPressed: if input.pressedButton != PointerButton.None: some(input.pointer)
                   else: input.pressed,
    buttonReleased: if input.releasedButton != PointerButton.None: some(input.pointer)
                    else: input.pointerReleased,
    held: input.held or input.middleHeld, wheel: input.wheel != vec2(0, 0),
    wheelDelta: input.wheel, shiftWheel: keyHeld(LShift) or keyHeld(RShift),
    surface: surface, pointerOutside: input.pointerOutside,
    keys: input.keys.len + input.released.len,
    text: input.hasText, focusBefore: focusBefore)

proc consumeScrollInput(ui: var WidgetUi) =
  if ui.gui.runtime.wheelEaten:
    ui.input.state.wheel = vec2(0, 0)
    ui.gui.runtime.wheelEaten = false
  if ui.gui.runtime.scrollPressEaten:
    ui.pointerUsed = true
    ui.input.state.pressed = none(Vec2)
    ui.gui.runtime.scrollPressEaten = false

proc routeInput*(ui: var WidgetUi; input: WidgetInput) =
  let oldFocus = ui.gui.focusedId
  ui.gui.runtime.layout.selectFocusSurface(ui.externalOverlays.keyboardSurface)
  ui.gui.runtime.routeFocus(oldFocus, ui.gui.focusedId)
  ui.gui.runtime.route(routeInputOf(input, ui.gui.focusedId, ui.externalOverlays.inputSurface))
  ui.routed = true

proc beginWidgets*(ui: var WidgetUi; viewport, visible: bumpy.Rect; input: WidgetInput) =
  activeUi = ui  ## ambient for the frame; ui.build save/restores around builds
  let pruneAnims = ui.gui.runtime.stats.freed > 0
  ui.gui.beginFrame(viewport)
  ui.gui.runtime.barPanel = ui.theme.panel
  ui.gui.runtime.barBorder = ui.theme.muted
  ui.visible = visible
  ui.gui.runtime.pointerViewport = some(visible)
  ui.input.state = input
  ui.interactionCache.clear()
  ui.forcedState = none(WidgetState)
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
  if pruneAnims:
    let context = ui
    ui.animations.prune(proc(id: WidgetId): bool =
      context.gui.runtime.isLive(id) or context.gui.widgetBounds(id).isSome)
  ui.animations.expireFades(ui.gui.frameIndex)
  let focusBefore = ui.gui.focusedId
  if not input.held:
    ui.draggingState = WidgetId()
    ui.dragCursor = CursorKind.Default
  if input.pointerReleased.isSome: ui.clickCapture = WidgetId()
  let inputBounds = if ui.externalOverlays.inputSurface == WidgetId(): visible
                    else: ui.gui.runtime.layout.surfaceBounds(ui.externalOverlays.inputSurface)
  if input.pressed.isSome and inputBounds.contains(input.pressed.get):
    let point = input.pressed.get
    ui.gui.focusPress(point.x, point.y)
  for key in input.keys:
    case key:
    of Tab:
      if not key.ctrl and not key.alt and not ui.tabClaimed:
        ui.gui.applyFocusInput([if key.shift: FocusPrevious else: FocusNext])
    of Enter:
      ui.gui.applyFocusInput([FocusActivate])
    of Text(text):
      if text == " ": ui.gui.applyFocusInput([FocusActivate])
    else: discard
  if ui.routed:
    ui.gui.runtime.routeFocus(focusBefore, ui.gui.focusedId)
  else:
    ui.gui.runtime.route(routeInputOf(input, focusBefore, ui.externalOverlays.inputSurface))
  consumeScrollInput(ui)
  ui.gui.runtime.stepScrolls()
  ui.routed = false
  if ui.seen and ui.theme != ui.lastTheme:
    ui.gui.invalidateAll()
    ui.gui.damageAll()
  ui.seen = true
  ui.lastTheme = ui.theme
  ui.lastVisible = ui.visible
  ui.runIslands()

func hitsVisibleSurface(ui: WidgetUi; id: WidgetId; point: Vec2): bool =
  let surface = ui.gui.runtime.layout.surfaceOf(id)
  if surface == WidgetId(): return ui.visible.contains(point)
  # A modal's backdrop is in the parent. Its contents are in the child.
  if id == surface and id == ui.gui.topModalKey and ui.visible.contains(point): return true
  ui.gui.runtime.layout.surfaceBounds(surface).contains(point)

func covers(ui: WidgetUi; id: WidgetId; point: Vec2): bool =
  let bounds = ui.gui.widgetBounds(id)
  bounds.isSome and ui.hitsVisibleSurface(id, point) and bounds.get.contains(point) and
    not ui.gui.occluded(id, point)

proc over*(ui: var WidgetUi; id: WidgetId; point: Vec2): bool =
  ui.gui.runtime.note(HoverBox, id)
  let bounds = ui.gui.widgetBounds(id)
  bounds.isSome and ui.hitsVisibleSurface(id, point) and bounds.get.contains(point) and
    not ui.gui.occluded(id, point)

proc hovered*(ui: var WidgetUi; id: WidgetId): bool =
  let forced = ui.activeForced()
  if forced.isSome:
    return forced.get in {WidgetState.Hovered, WidgetState.Depressed}
  ui.gui.runtime.note(HoverBox, id)
  not ui.input.state.pointerOutside and
    ui.gui.runtime.pointerHit(id, ui.input.state.pointer, ui.externalOverlays.inputSurface)

proc hoveredUnnoted*(ui: var WidgetUi; id: WidgetId): bool =
  ## Sample hover without subscribing the current region to changes.
  let forced = ui.activeForced()
  if forced.isSome: return forced.get in {WidgetState.Hovered, WidgetState.Depressed}
  not ui.input.state.pointerOutside and
    ui.gui.runtime.pointerHit(id, ui.input.state.pointer, ui.externalOverlays.inputSurface)

func cursorSuppressed*(ui: WidgetUi): bool =
  ## forced disabled previews declare no pointer cursor
  ui.activeForced() == some(WidgetState.Disabled)

proc effDisabled(ui: var WidgetUi; id: WidgetId): bool =
  if ui.interactionCache.hasKey(id):
    return ui.interactionCache[id].disabled
  ui.activeForced() == some(WidgetState.Disabled)

proc effDepressed(ui: var WidgetUi; id: WidgetId): bool =
  if ui.interactionCache.hasKey(id):
    return ui.interactionCache[id].depressed
  let forced = ui.activeForced()
  if forced.isSome:
    return forced.get == WidgetState.Depressed
  (ui.pressCapture == id or ui.clickCapture == id or
   ui.draggingState == id) and ui.input.state.held

proc visualState*(ui: var WidgetUi; id: WidgetId; enabled = true): WidgetState =
  ## resting visual state for custom paint: disabled > depressed >
  ## focused > hovered > normal. pass enabled=false for widgets that
  ## can be turned off - they report WidgetState.Disabled and don't interact.
  ## a forced state (see forcedState) wins over real sampling, except
  ## a real disabled, which always shows as disabled
  if not enabled: return WidgetState.Disabled
  if ui.interactionCache.hasKey(id) and ui.interactionCache[id].disabled:
    return WidgetState.Disabled
  let forced = ui.activeForced()
  if forced.isSome: return forced.get
  if ui.effDepressed(id): return WidgetState.Depressed
  if ui.focused(id): return WidgetState.Focused
  if ui.hovered(id): return WidgetState.Hovered
  WidgetState.Normal

func shade*(ink: chroma.Color; factor: float32): chroma.Color =
  ## scale rgb, keep alpha - the depressed/disabled paint primitive
  color(clamp(ink.r * factor, 0'f32, 1'f32),
        clamp(ink.g * factor, 0'f32, 1'f32),
        clamp(ink.b * factor, 0'f32, 1'f32), ink.a)

proc clicked*(ui: var WidgetUi; id: WidgetId): bool =
  if not ui.cursorSuppressed(): ui.noteCursor(id, CursorKind.Pointer)
  ui.gui.runtime.note(PressBox, id)
  if ui.activeForced().isSome: return false
  if not ui.pointerUsed and ui.input.state.pressed.isSome and
      ui.covers(id, ui.input.state.pressed.get):
    ui.pointerUsed = true
    ui.clickCapture = id
    return true

proc activated*(ui: var WidgetUi; id: WidgetId): bool =
  ## cache first: Button already consumed the press via
  ## interactionOf, so a direct clicked re-check would miss
  if ui.interactionCache.hasKey(id):
    return ui.interactionCache[id].activated
  if ui.activeForced().isSome:
    if not ui.cursorSuppressed(): ui.noteCursor(id, CursorKind.Pointer)
    ui.gui.runtime.note(PressBox, id)
    return false
  ui.clicked(id) or keyActivated(id)

proc interactionOf*(ui: var WidgetUi; id: WidgetId; enabled = true): InteractionState =
  if ui.interactionCache.hasKey(id):
    result = ui.interactionCache[id]
  else:
    let overNow = enabled and ui.hovered(id)
    let focNow = ui.focused(id)
    let prev = ui.prevInteraction.getOrDefault(id)
    if not enabled:
      result.disabled = true
      if ui.input.state.pointerReleased.isSome and ui.pressCapture == id:
        ui.pressCapture = WidgetId()
    else:
      if not ui.cursorSuppressed(): ui.noteCursor(id, CursorKind.Pointer)
      result.hovered = overNow
      result.focused = focNow
      result.pressedNow = ui.clicked(id)
      if result.pressedNow:
        ui.pressCapture = id
      result.activated = result.pressedNow or keyActivated(id)
      if ui.input.state.pointerReleased.isSome:
        ui.gui.runtime.note(PressBox, id)
        if ui.pressCapture == id:
          result.releasedNow = true
          ui.pressCapture = WidgetId()
      if ui.pressCapture == id:
        ui.gui.runtime.note(HeldAny)
      result.heldInside = ui.pressCapture == id and result.hovered
      result.depressed = ui.pressCapture == id
      result.hoverEntered = result.hovered and not prev.hovered
      result.hoverLeft = prev.hovered and not result.hovered
      result.gainedFocus = gainedFocus(id)
      result.lostFocus = prev.focused and not result.focused
    let activeForced = ui.activeForced()
    if enabled and activeForced.isSome:
      # preview: report the forced visuals, fire nothing, and don't
      # pollute prevInteraction (edges resume from real state after)
      let forced = activeForced.get
      result.disabled = forced == WidgetState.Disabled
      result.hovered = forced in {WidgetState.Hovered, WidgetState.Depressed}
      result.focused = forced == WidgetState.Focused
      result.depressed = forced == WidgetState.Depressed
      result.heldInside = result.depressed
      result.pressedNow = false
      result.activated = false
      result.releasedNow = false
      result.hoverEntered = false
      result.hoverLeft = false
      result.gainedFocus = false
      result.lostFocus = false
    if ui.activeForced().isNone: ui.prevInteraction[id] = result
    ui.interactionCache[id] = result

func hasKey*(input: WidgetInput; kind: KeyEventKind): bool =
  for stroke in input.keys:
    if stroke.kindOf == kind: return true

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

const
  ControlHeight* = 28'f32
  ControlTextSize* = 14'f32
  ControlRadius = 3'f32

func fill*(ink: chroma.Color; radius = ControlRadius; area = DrawArea()): DrawCommand =
  PaintRoundedRect(roundedFill: ink, radius: radius, area: area)

func outline*(ink: chroma.Color; area = insetArea(0.5, 0.5, 0.5, 0.5)): DrawCommand =
  OutlineRoundedRect(roundedStroke: ink, cornerRadius: ControlRadius, area: area)

proc textPaint*(ui: WidgetUi; label: string; size: float32; ink: chroma.Color;
                area = insetArea(10, 0, 10, 0)): DrawCommand =
  let font = ui.font
  CustomDraw(area: area, signature: hash((label, size, ink.r, ink.g, ink.b, ink.a)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect;
                                   options: DrawOptions) =
    font.drawWidgetText(artist, label, bounds, size, ink))

proc controlFill*(ui: var WidgetUi; id: WidgetId; selected: bool; flat = false): chroma.Color =
  ## resting fill: disabled dims, depressed darkens, hovered lifts,
  ## selected accents - custom interactive widgets get all four states
  ## for free by painting with this (and controlBorder for the outline)
  let base = if selected and flat: withAlpha(ui.theme.accent, 0.16'f32)
             elif selected: ui.theme.accent
             elif flat: withAlpha(ui.theme.field, 0'f32)
             else: ui.theme.field
  let forced = ui.activeForced()
  let hov = if ui.interactionCache.hasKey(id): ui.interactionCache[id].hovered
            elif forced.isSome: forced.get in {WidgetState.Hovered, WidgetState.Depressed}
            else: ui.hovered(id)
  let target = if ui.effDisabled(id): withAlpha(base, 0.45'f32)
               elif ui.effDepressed(id) and flat: withAlpha(ui.theme.accent, 0.26'f32)
               elif ui.effDepressed(id): shade(base, 0.72'f32)
               elif selected: base
               elif hov: ui.theme.border
               else: base
  ui.animColor(widgetId(id.widgetIdLabel & "/fill"), target, parent = id)

proc controlBorder*(ui: var WidgetUi; id: WidgetId): chroma.Color =
  let target = if ui.effDisabled(id): withAlpha(ui.theme.border, 0.45'f32)
               elif ui.effDepressed(id) or ui.focused(id): ui.theme.accent
               else: ui.theme.border
  ui.animColor(widgetId(id.widgetIdLabel & "/border"), target, parent = id)

proc childId*(key: string; child: string): WidgetId = widgetId(key & "/" & child)

proc pressIn*(ui: var WidgetUi; id: WidgetId; area: bumpy.Rect): Option[Vec2] =
  ui.gui.runtime.note(PressBox, id)
  let press = ui.input.state.pressed
  if press.isSome and area.contains(press.get): press else: none(Vec2)

proc pressIn*(ui: var WidgetUi; id: WidgetId): Option[Vec2] =
  ui.gui.runtime.note(PressBox, id)
  let press = ui.input.state.pressed
  if press.isSome and ui.covers(id, press.get): press else: none(Vec2)

proc capture*(ui: var WidgetUi; id: WidgetId; cursor = CursorKind.Pointer) =
  ## pointer is held by this widget until release; `cursor` stays up
  ## for the whole drag, even outside the widget's box
  ui.gui.runtime.note(HeldAny)
  ui.dragCursor = cursor
  if ui.draggingState != id:
    ui.draggingState = id
    ui.gui.runtime.contextWrite(ord(DraggingField))

func dragCursorHeld*(ui: WidgetUi): Option[CursorKind] =
  if ui.draggingState != WidgetId() and ui.input.state.held:
    some(ui.dragCursor)
  else:
    none(CursorKind)

proc capturing*(ui: var WidgetUi; id: WidgetId): Option[Vec2] =
  if ui.draggingState != id: return none(Vec2)
  ui.gui.runtime.note(HeldAny)
  if ui.input.state.held: some(ui.input.state.pointer) else: none(Vec2)

proc takeWheel*(ui: var WidgetUi; id: WidgetId; area: bumpy.Rect): Vec2 =
  ## id is the claiming widget: like clicks, wheel only lands when no
  ## higher layer (modal/popover) covers the pointer
  ui.gui.runtime.note(WheelArea)
  let wheel = ui.input.state.wheel
  if wheel == vec2(0, 0): return
  let point = ui.input.state.pointer
  if ui.visible.contains(point) and area.contains(point) and
      not ui.gui.occluded(id, point):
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

func overlayMonitor*(ui: WidgetUi; key: WidgetId): OverlayMonitor =
  ui.externalOverlays.overlayMonitor(key)

proc overlayMonitorFor*(ui: var WidgetUi; key: WidgetId;
                       presentation: OverlayPresentation): OverlayMonitor =
  ui.externalOverlays.overlayMonitorFor(key, presentation)

proc workAreaLogical*(ui: var WidgetUi; monitor: OverlayMonitor): tuple[w, h: float32] =
  ## fullscreen size in logical units: the usable work area (below any
  ## bar/panel), not the full monitor. Cached per monitor (see
  ## ExternalOverlayState.workArea), refreshed on display changes.
  let wa = ui.externalOverlays.workArea(monitor)
  if monitor.units == OverlayMonitorUnits.PhysicalPixels:
    let s = max(1'f32, monitor.scale)
    (wa.w.float32 / s, wa.h.float32 / s)
  else:
    (wa.w.float32, wa.h.float32)

func overlayStatus*(ui: WidgetUi; key: WidgetId): OverlayStatus =
  ui.externalOverlays.overlayStatus(key)

proc overlayStatus*(ui: WidgetUi; key: string): OverlayStatus =
  ui.overlayStatus(widgetId(key))

proc requestOverlayWindowAction*(ui: var WidgetUi; key: WidgetId; action: string) =
  ## ask the external helper window for `key` to minimize/fullscreen itself
  ## ("minimize" | "fullscreen"); queued if the entry does not exist yet
  ui.externalOverlays.requestWindowAction(key, action)

proc takeKey*(ui: var WidgetUi; kind: KeyEventKind): bool =
  ui.gui.runtime.note(KeysAny)
  for i, stroke in ui.input.state.keys:
    if stroke.kindOf == kind:
      ui.input.state.keys.delete(i)
      return true

# --- ambient forwards: ui.foo(args) -> foo(args) ------------------------
# bodies of widgets (and author code inside ui.build) call these without
# threading ui; each forwards to the ui-taking original above.

proc textPaint*(label: string; size: float32; ink: chroma.Color;
                area = insetArea(10, 0, 10, 0)): DrawCommand =
  currentUi().textPaint(label, size, ink, area)

proc textWidth*(text: string; size: float32): float32 =
  currentUi().font.textWidth(text, size)

proc pressIn*(id: WidgetId; area: bumpy.Rect): Option[Vec2] =
  currentUi().pressIn(id, area)
proc pressIn*(id: WidgetId): Option[Vec2] = currentUi().pressIn(id)
proc clicked*(id: WidgetId): bool = currentUi().clicked(id)
proc activated*(id: WidgetId): bool = currentUi().activated(id)
proc hovered*(id: WidgetId): bool = currentUi().hovered(id)
proc isFocused*(id: WidgetId): bool = currentUi().focused(id)
proc visualState*(id: WidgetId; enabled = true): WidgetState =
  currentUi().visualState(id, enabled)
proc capture*(id: WidgetId; cursor = CursorKind.Pointer) =
  currentUi().capture(id, cursor)
proc capturing*(id: WidgetId): Option[Vec2] = currentUi().capturing(id)
proc takeKey*(kind: KeyEventKind): bool = currentUi().takeKey(kind)
proc takeWheel*(id: WidgetId; area: bumpy.Rect): Vec2 =
  currentUi().takeWheel(id, area)
proc takeWheelOver*(id: WidgetId): Vec2 = currentUi().takeWheelOver(id)
proc pressedAt*(): Option[Vec2] = currentUi().pressedAt()
proc over*(id: WidgetId; point: Vec2): bool = currentUi().over(id, point)
proc cursorSuppressed*(): bool = currentUi().cursorSuppressed()
proc inLayer*(key: WidgetId; point: Vec2): bool =
  currentUi().inLayer(key, point)
proc overlayStatus*(key: WidgetId): OverlayStatus =
  currentUi().overlayStatus(key)
proc overlayStatus*(key: string): OverlayStatus =
  currentUi().overlayStatus(key)
proc overlayMonitorFor*(key: WidgetId;
                        presentation: OverlayPresentation): OverlayMonitor =
  currentUi().overlayMonitorFor(key, presentation)
proc overlayMonitor*(key: WidgetId): OverlayMonitor =
  currentUi().overlayMonitor(key)
proc requestOverlayWindowAction*(key: WidgetId; action: string) =
  currentUi().requestOverlayWindowAction(key, action)
proc interactionOf*(id: WidgetId; enabled = true): InteractionState =
  currentUi().interactionOf(id, enabled)
proc activeForced*(): Option[WidgetState] = currentUi().activeForced()
proc dragCursorHeld*(): Option[CursorKind] = currentUi().dragCursorHeld()
proc noteCursor*(id: WidgetId; kind: CursorKind) =
  currentUi().noteCursor(id, kind)
proc flushReads*() = currentUi().flushReads()
proc viewport*(): Rect = currentUi().viewport()
proc controlFill*(id: WidgetId; selected: bool; flat = false): chroma.Color =
  currentUi().controlFill(id, selected, flat)
proc controlBorder*(id: WidgetId): chroma.Color =
  currentUi().controlBorder(id)
proc animStep*[T](a: var Animated[T]; target: T): T =
  currentUi().animStep(a, target)
proc animate*[T](key: WidgetId; target: T; transition: Transition;
                 parent = WidgetId()): T =
  currentUi().animate(key, target, transition, parent)
proc animColor*(key: WidgetId; target: chroma.Color;
                rate = 20'f32; parent = WidgetId()): chroma.Color =
  currentUi().animColor(key, target, rate, parent)
proc animFloat*(key: WidgetId; target: float32;
                mode = AnimMode.Spring; curve = EaseOutCubic;
                duration = 0.25'f32; rate = 20'f32;
                stiffness = 180'f32; damping = 16'f32;
                epsilon = 0.01'f32; parent = WidgetId()): float32 =
  currentUi().animFloat(key, target, mode, curve, duration, rate,
                        stiffness, damping, epsilon, parent)
proc animVec2*(key: WidgetId; target: Vec2;
               mode = AnimMode.Damp; rate = 20'f32; stiffness = 180'f32;
               damping = 16'f32; parent = WidgetId()): Vec2 =
  currentUi().animVec2(key, target, mode, rate, stiffness, damping, parent)
proc animRect*(key: WidgetId; target: bumpy.Rect;
               mode = AnimMode.Spring; stiffness = 260'f32; damping = 32'f32;
               rate = 20'f32; parent = WidgetId()): bumpy.Rect =
  currentUi().animRect(key, target, mode, stiffness, damping, rate, parent)

proc dialogs*(): var Table[WidgetId, DialogPlacement] =
  currentUi().dialogs()
proc docks*(): var Table[WidgetId, DockState] = currentUi().docks()
proc dockChanged*() = currentUi().dockChanged()
proc menuBar*(): var seq[WidgetId] = currentUi().menuBar()
proc menuBarLast*(): seq[WidgetId] = currentUi().menuBarLast()

template currentPopup*(): WidgetId = currentUi().popup()
proc setCurrentPopup*(value: WidgetId) = currentUi().popup = value
template currentDragging*(): WidgetId = currentUi().dragging()
proc setCurrentDragging*(value: WidgetId) = currentUi().dragging = value
template currentSubMenu*(): WidgetId = currentUi().subMenu()
proc setCurrentSubMenu*(value: WidgetId) = currentUi().subMenu = value
template currentMenuCursor*(): int = currentUi().menuCursor()
proc setCurrentMenuCursor*(value: int) = currentUi().menuCursor = value
template currentMenuItems*(): int = currentUi().menuItems()
proc setCurrentMenuItems*(value: int) = currentUi().menuItems = value

# gui forwards (ui.gui.X -> X)
proc widgetBounds*(id: WidgetId): Option[Rect] =
  currentUi().gui.widgetBounds(id)
proc occluded*(id: WidgetId; x, y: float32): bool =
  currentUi().gui.occluded(id, vec2(x, y))
proc occluded*(id: WidgetId; point: Vec2): bool =
  currentUi().gui.occluded(id, point)
proc layerOf*(id: WidgetId): int = currentUi().gui.layerOf(id)
proc topModalKey*(): WidgetId = currentUi().gui.topModalKey()
proc invalidateAll*() = currentUi().gui.invalidateAll()
proc paint*(id: WidgetId; command: sink DrawCommand) =
  currentUi().gui.paint(id, command)
proc paint*[Widget](widget: LayoutNode[Widget]; command: sink DrawCommand) =
  currentUi().gui.paint(widget, command)
proc paintAt*(at: int; id: WidgetId; command: sink DrawCommand) =
  currentUi().gui.paintAt(at, id, command)
proc floatLayer*(layer: sink LayerSpec[WidgetId]) =
  currentUi().gui.floatLayer(layer)

# ambient forward
proc dialogFade*(key: WidgetId; closing: bool;
                 duration = 0.14'f32; curve = EaseOutCubic): float32 =
  currentUi().dialogFade(key, closing, duration, curve)

# ambient forward
proc noteFocusStop*(id: WidgetId) = currentUi().noteFocusStop(id)
proc frameIndex*(): int = currentUi().gui.frameIndex
proc frameTime*(): int64 = currentUi().gui.frameTime
proc frameDelta*(): float32 = currentUi().gui.frameDelta
proc setAnimationSpeed*(speed: float32) =
  currentUi().gui.setAnimationSpeed(speed)
