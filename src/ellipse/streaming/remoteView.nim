import std/[hashes, options, tables]
import bumpy
import vmath
import ./client
import ./protocol
import ../ui/gui
import ../ui/runtime/interest
import ../ui/widgets/context

type RemoteViewState = object
  session: RemoteSession
  captured: bool
  lastFocus: FocusMsg
  focusSent: bool

var remoteViews: Table[WidgetId, RemoteViewState]

proc registerRemoteSession*(key: WidgetId; session: RemoteSession) =
  remoteViews[key] = RemoteViewState(session: session)

proc remoteSessionFor*(key: WidgetId; socketPath: string): RemoteSession =
  if remoteViews.hasKey(key) and remoteViews[key].session != nil:
    result = remoteViews[key].session
  else:
    result = newRemoteSession(socketPath)
    remoteViews[key] = RemoteViewState(session: result)

proc remoteContent(ui: var WidgetUi; id: WidgetId; bounds: bumpy.Rect;
                   width, height: Length): WidgetNode =
  var state = remoteViews[id]
  let session = state.session
  ui.watchCell(session.frameWatched)
  registerFocus(id, 0)
  let inter = ui.interactionOf(id)
  let input = WidgetInput(
    pointer: ui.input.pointer(), pressed: ui.input.pressed(),
    pointerReleased: ui.input.pointerReleased(),
    pressedButton: ui.input.pressedButton(),
    releasedButton: ui.input.releasedButton(),
    held: ui.input.held(), middleHeld: ui.input.middleHeld(),
    wheel: ui.input.wheel(), keys: ui.input.keys(), released: ui.input.released())
  if bounds.w > 0 and bounds.h > 0:
    session.sendViewport(vec2(bounds.w, bounds.h), ui.gui.runtime.canvasScale)
  let pointerLocal = vec2(input.pointer.x - bounds.x, input.pointer.y - bounds.y)
  let focusNow = FocusMsg(
    windowFocused: true,
    viewFocused: inter.focused,
    pointerInside: inter.hovered or state.captured)
  if not state.focusSent or focusNow != state.lastFocus:
    state.lastFocus = focusNow
    state.focusSent = true
    session.sendFocus(focusNow)
  let pointerActive = inter.hovered or state.captured
  if pointerActive:
    var msg = inputToWire(input)
    msg.pointerX = pointerLocal.x
    msg.pointerY = pointerLocal.y
    if msg.hasPressed:
      msg.pressedX = pointerLocal.x
      msg.pressedY = pointerLocal.y
    if msg.hasReleased:
      msg.releasedX = pointerLocal.x
      msg.releasedY = pointerLocal.y
    msg.keys.setLen(0)
    msg.released.setLen(0)
    session.sendInput(msg)
    if inter.pressedNow:
      state.captured = true
    if inter.releasedNow:
      state.captured = false
  if inter.focused:
    var keyMsg = InputMsg(pointerX: pointerLocal.x, pointerY: pointerLocal.y)
    for key in input.keys: keyMsg.keys.add keyToWire(key)
    for key in input.released: keyMsg.released.add keyToWire(key)
    if keyMsg.keys.len > 0 or keyMsg.released.len > 0:
      session.sendInput(keyMsg)
  if inter.hovered or state.captured:
    if session.cursorVisible:
      ui.noteCursor(id, session.cursor())
  remoteViews[id] = state
  let command = CustomDraw(
    signature: hash((session.frameSeq, session.canvasW, session.canvasH)),
    paint: proc(artist: Artist2D; paintBounds: bumpy.Rect; options: DrawOptions) =
      let mirror = session.mirrorTexture()
      if mirror != nil:
        let size = mirror.size
        if size.x > 0 and size.y > 0:
          artist.draw(mirror.sprite(rect(0'f32, 0'f32, size.x, size.y)), paintBounds))
  let boxWidth = if width.isSet: width else: containerFraction(1.0'f32)
  let boxHeight = if height.isSet: height else: containerFraction(1.0'f32)
  let contentId = widgetId(widgetIdLabel(id) & "/content")
  result = ui.gui.build:
    box(contentId, id = contentId, width = boxWidth, height = boxHeight):
      fill(ui.theme.panel)
      command

template RemoteStreamView*(ui: var WidgetUi; key: string; socketPath: string;
                            width = Length(); height = Length();
                            grow = 1'f32; shrink = 1'f32;
                            limits = SizeLimits(); backdrop = true;
                            artist: Artist2D = nil): WidgetNode =
  block:
    let remoteId = widgetId(key)
    discard remoteSessionFor(remoteId, socketPath)
    if artist != nil:
      remoteViews[remoteId].session.setArtist(artist)
    block:
      let remoteRuntime = addr ui.gui.runtime
      remoteViews[remoteId].session.wakeProc = proc() = remoteRuntime[].requestFrame()
    if backdrop:
      ui.gui.paint(remoteId, fill(ui.theme.panel, 0'f32))
      ui.gui.paint(remoteId, outline(ui.theme.border))
    let bounds = ui.gui.widgetBounds(remoteId).get(rect(0'f32, 0'f32, 0'f32, 0'f32))
    ui.flushReads()
    let entry = ui.gui.enterRegion(remoteId, onChange(),
      hash((bounds.x, bounds.y, bounds.w, bounds.h,
        remoteViews[remoteId].session.frameSeq)), true)
    ui.gui.runtime.setHostViewport(entry.slot, bounds, width, height,
                                   grow, shrink, limits)
    if entry.run:
      var content: WidgetNode
      var done = false
      try:
        content = remoteContent(ui, remoteId, bounds, width, height)
        done = true
      finally:
        ui.flushReads()
        if not done: ui.gui.abortRegion(entry)
      ui.gui.leaveRegion(entry, content)
    ui.gui.placeholder(entry)

template DumbClient*(ui: var WidgetUi; key: string; socketPath: string;
                     width = Length(); height = Length();
                     grow = 1'f32; shrink = 1'f32;
                     limits = SizeLimits(); backdrop = true;
                     artist: Artist2D = nil): WidgetNode =
  RemoteStreamView(ui, key, socketPath, width, height, grow, shrink, limits, backdrop, artist)
