import std/[hashes, options, tables]
import bumpy
import vmath
import ./client
import ./protocol
import ../platform/fdwatch
import ../ui/gui
import ../ui/runtime/interest
import ../ui/widgets/context

type RemoteViewState = object
  session: RemoteSession
  captured: bool
  lastFocus: FocusMsg
  focusSent: bool
  lastSent: InputMsg
  hasSent: bool

var remoteViews: Table[WidgetId, RemoteViewState]

proc registerRemoteSession*(key: WidgetId; session: RemoteSession) =
  ## (re)bind a view key to a session, keeping the wake hook installed
  ## by earlier expansions so first frames after a reconnect still wake
  ## the host frame loop
  var state = remoteViews.getOrDefault(key)
  state.session = session
  state.captured = false
  state.focusSent = false
  state.lastFocus = FocusMsg()
  state.lastSent = InputMsg()
  state.hasSent = false
  remoteViews[key] = state

proc remoteSessionFor*(key: WidgetId; socketPath: string): RemoteSession =
  if remoteViews.hasKey(key) and remoteViews[key].session != nil:
    result = remoteViews[key].session
  else:
    result = newRemoteSession(socketPath)
    remoteViews[key] = RemoteViewState(session: result)

proc motionEcho(last: InputMsg; msg: InputMsg): bool =
  ## true when msg carries no edges/wheel/keys and the motion state is
  ## identical to the last sent message: forwarding it again would only
  ## wake the server for an empty frame
  msg.pointerX == last.pointerX and msg.pointerY == last.pointerY and
    msg.held == last.held and msg.middleHeld == last.middleHeld and
    not msg.hasPressed and not msg.hasReleased and
    msg.pressedButton == 0 and msg.releasedButton == 0 and
    msg.wheelX == 0 and msg.wheelY == 0

proc forwardRemoteInput(ui: var WidgetUi; id: WidgetId; bounds: bumpy.Rect;
                         canvasScale: float32) =
  ## viewport/focus/pointer/key forwarding for one remote view. Runs in
  ## the PARENT region (this template expands there, before the remote
  ## region is entered): the input kinds are noted on the parent, so
  ## pointer motion reruns only the parent build that forwards it -
  ## never the remote content region, whose segment and damage stay
  ## untouched until a new frame or a bounds change actually lands.
  var state = remoteViews[id]
  let session = state.session
  if session == nil: return
  ui.gui.runtime.note(PointerArea)
  ui.gui.runtime.note(PressAny)
  ui.gui.runtime.note(HeldAny)
  ui.gui.runtime.note(WheelArea)
  ui.gui.runtime.note(KeysAny)
  registerFocus(id, 0)
  let inter = ui.interactionOf(id)
  let raw = ui.inputSnapshot()
  if bounds.w > 0 and bounds.h > 0:
    session.sendViewport(vec2(bounds.w, bounds.h), canvasScale)
  let pointerLocal = vec2(raw.pointer.x - bounds.x, raw.pointer.y - bounds.y)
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
    var msg = inputToWire(raw)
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
    if not state.hasSent or not motionEcho(state.lastSent, msg):
      session.sendInput(msg)
      state.lastSent = msg
      state.hasSent = true
    if inter.pressedNow:
      state.captured = true
    if inter.releasedNow:
      state.captured = false
  if inter.focused:
    var keyMsg = InputMsg(pointerX: pointerLocal.x, pointerY: pointerLocal.y)
    for key in raw.keys: keyMsg.keys.add keyToWire(key)
    for key in raw.released: keyMsg.released.add keyToWire(key)
    if keyMsg.keys.len > 0 or keyMsg.released.len > 0:
      session.sendInput(keyMsg)
  if inter.hovered or state.captured:
    if session.cursorVisible:
      ui.noteCursor(id, session.cursor())
  remoteViews[id] = state

proc remoteContent(ui: var WidgetUi; id: WidgetId;
                   width, height: Length): WidgetNode =
  ## pure render half of the view: reruns only when the watched frame
  ## counter or the entered deps (bounds + frameSeq) change
  let session = remoteViews[id].session
  ui.watchCell(session.frameWatched)
  let mirror = session.mirrorTexture()
  let dispW = if mirror != nil: int(mirror.size.x) else: 0
  let dispH = if mirror != nil: int(mirror.size.y) else: 0
  let command = CustomDraw(
    signature: hash((session.frameSeq, dispW, dispH)),
    paint: proc(artist: Artist2D; paintBounds: bumpy.Rect; options: DrawOptions) =
      let mirror = session.mirrorTexture()
      if mirror != nil:
        let size = mirror.size
        if size.x > 0 and size.y > 0:
          artist.draw(mirror.sprite(rect(0'f32, 0'f32, size.x, size.y)), paintBounds))
  let boxWidth = if width.isSet: width else: containerFraction(1.0'f32)
  let boxHeight = if height.isSet: height else: containerFraction(1.0'f32)
  let contentId = widgetId(widgetIdLabel(id) & "/content")
  result = ui.build:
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
      remoteViews[remoteId].session.wakeProc = proc() =
        remoteRuntime[].requestFrame()
        wakeFdWatch()
    if backdrop:
      ui.gui.paint(remoteId, fill(ui.theme.panel, 0'f32))
      ui.gui.paint(remoteId, outline(ui.theme.border))
    let bounds = ui.gui.widgetBounds(remoteId).get(rect(0'f32, 0'f32, 0'f32, 0'f32))
    forwardRemoteInput(ui, remoteId, bounds, ui.gui.runtime.canvasScale)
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
        content = remoteContent(ui, remoteId, width, height)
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