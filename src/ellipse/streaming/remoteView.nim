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

proc captureRemoteInput(ui: var WidgetUi; id: WidgetId):
    proc(bounds: bumpy.Rect; scale: float32) {.closure.} =
  ## Note input interests in the parent, then forward once layout has placed
  ## the remote view. The observer still sends viewport changes if only an
  ## ancestor relayouts and this builder is skipped.
  ui.gui.runtime.note(PointerArea)
  ui.gui.runtime.note(PressAny)
  ui.gui.runtime.note(HeldAny)
  ui.gui.runtime.note(WheelArea)
  ui.gui.runtime.note(KeysAny)
  registerFocus(id, 0)
  let inter = ui.interactionOf(id)
  let raw = ui.inputSnapshot()
  let session = remoteViews[id].session
  let captured = remoteViews[id].captured
  if (inter.hovered or captured) and session.cursorVisible:
    ui.noteCursor(id, session.cursor())
  var forwarded = false
  result = proc(bounds: bumpy.Rect; scale: float32) =
    var state = remoteViews[id]
    if state.session != session: return
    let logical = vec2(bounds.w, bounds.h)
    session.sendViewport(logical, scale)
    if forwarded: return
    forwarded = true
    let focusNow = FocusMsg(windowFocused: true, viewFocused: inter.focused,
      pointerInside: inter.hovered or state.captured)
    if not state.focusSent or focusNow != state.lastFocus:
      state.lastFocus = focusNow
      state.focusSent = true
      session.sendFocus(focusNow)
    let matches = session.viewportMatches(logical, scale)
    let pointerLocal = raw.pointer - vec2(bounds.x, bounds.y)
    if state.captured or (inter.hovered and matches):
      var msg = inputToWire(raw)
      let offset = vec2(bounds.x, bounds.y)
      msg.pointerX = pointerLocal.x
      msg.pointerY = pointerLocal.y
      if raw.pressed.isSome:
        let position = raw.pressed.get - offset
        msg.pressedX = position.x
        msg.pressedY = position.y
      if raw.pointerReleased.isSome:
        let position = raw.pointerReleased.get - offset
        msg.releasedX = position.x
        msg.releasedY = position.y
      msg.keys.setLen(0)
      msg.released.setLen(0)
      if not matches:
        msg.hasPressed = false
        msg.pressedButton = 0
        msg.wheelX = 0
        msg.wheelY = 0
      if not state.hasSent or not motionEcho(state.lastSent, msg):
        session.sendInput(msg)
        state.lastSent = msg
        state.hasSent = true
      if matches and inter.pressedNow:
        state.captured = true
      if inter.releasedNow or msg.hasReleased or (not msg.held and not msg.middleHeld):
        state.captured = false
    if inter.focused:
      var keyMsg = InputMsg(pointerX: pointerLocal.x, pointerY: pointerLocal.y,
        held: state.captured and raw.held, middleHeld: state.captured and raw.middleHeld)
      for key in raw.keys: keyMsg.keys.add keyToWire(key)
      for key in raw.released: keyMsg.released.add keyToWire(key)
      if keyMsg.keys.len > 0 or keyMsg.released.len > 0:
        session.sendInput(keyMsg)
    remoteViews[id] = state

proc remoteContent(ui: var WidgetUi; id: WidgetId;
                   width, height: Length): WidgetNode =
  ## pure render half of the view: reruns only when the watched frame
  ## counter or the entered deps (bounds + frameSeq) change
  let session = remoteViews[id].session
  ui.watchCell(session.frameWatched)
  let command = CustomDraw(
    signature: hash(session.frameSeq),
    paint: proc(artist: Artist2D; paintBounds: bumpy.Rect; options: DrawOptions) =
      let mirror = session.mirrorTexture()
      if mirror != nil:
        artist.drawPixelTexture(mirror, session.displayExtent(), paintBounds))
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
    let observePlacement = captureRemoteInput(ui, remoteId)
    ui.flushReads()
    let entry = ui.gui.enterRegion(remoteId, onChange(),
      hash((bounds.x, bounds.y, bounds.w, bounds.h,
        remoteViews[remoteId].session.frameSeq)), true)
    ui.gui.runtime.setHostViewport(entry.slot, bounds, width, height,
                                   grow, shrink, limits)
    ui.gui.runtime.observeHostPlacement(entry.slot, observePlacement)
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
