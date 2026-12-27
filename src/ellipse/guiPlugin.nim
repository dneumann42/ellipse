import std/[math, monotimes, options, os, times]
import sdl3
import plugnim
import ./orders
import ./applications
import ./drops
import ./ui/widgets/[context, tooltip, debugOverlay]
import ./drawing/artist2d
import ./benchmarking/guiTiming
import ./input/sdlWidgetInput
import ./input/actions
export sdlWidgetInput
import ./platform/cursors
when defined(windows):
  import ./platform/fdwatchStub
else:
  import ./platform/fdwatch
import ./ui/externalOverlays
export externalOverlays

proc popPumpEvents(): seq[Event]

const
  GuiPumpCapacity = 4096
  GuiPumpTextCapacity = 4096

var
  guiPumpBuf: ptr UncheckedArray[Event]
  guiPumpHead, guiPumpTail, guiPumpLen: int
  guiPumpMutex: SdlMutex
  guiPumpCond: SdlCondition
  guiPumpStop: bool
  guiPumpStarted: bool
  guiPumpThread: Thread[void]
  guiPumpTextBuf: ptr UncheckedArray[ptr byte]
  guiPumpTextHead, guiPumpTextTail, guiPumpTextLen: int
  guiPumpDropBuf: ptr UncheckedArray[ptr byte]
  guiPumpDropHead, guiPumpDropTail, guiPumpDropLen: int

proc dupSharedText(p: cstring): cstring =
  if p.isNil:
    return nil
  let chars = cast[ptr UncheckedArray[char]](p)
  if chars[0] == '\0':
    return nil
  var n = 0
  while chars[n] != '\0':
    inc n
  result = cast[cstring](allocShared(n + 1))
  copyMem(result, p, n + 1)

proc freeSharedText(p: cstring) =
  if not p.isNil:
    freeShared(cast[ptr byte](p))

proc enqueuePumpTextLocked(p: cstring) =
  guiPumpTextBuf[guiPumpTextTail] = cast[ptr byte](p)
  guiPumpTextTail = (guiPumpTextTail + 1) mod GuiPumpTextCapacity
  inc guiPumpTextLen

proc dequeuePumpTextLocked(): cstring =
  if guiPumpTextLen == 0:
    return nil
  result = cast[cstring](guiPumpTextBuf[guiPumpTextHead])
  guiPumpTextBuf[guiPumpTextHead] = nil
  guiPumpTextHead = (guiPumpTextHead + 1) mod GuiPumpTextCapacity
  dec guiPumpTextLen

proc enqueuePumpDropLocked(p: cstring) =
  guiPumpDropBuf[guiPumpDropTail] = cast[ptr byte](p)
  guiPumpDropTail = (guiPumpDropTail + 1) mod GuiPumpTextCapacity
  inc guiPumpDropLen

proc dequeuePumpDropLocked(): cstring =
  if guiPumpDropLen == 0:
    return nil
  result = cast[cstring](guiPumpDropBuf[guiPumpDropHead])
  guiPumpDropBuf[guiPumpDropHead] = nil
  guiPumpDropHead = (guiPumpDropHead + 1) mod GuiPumpTextCapacity
  dec guiPumpDropLen

proc takePumpDropLocked(): cstring =
  dequeuePumpDropLocked()

proc takePumpTextLocked(): cstring =
  dequeuePumpTextLocked()

proc processEvents*(app: var Application) =
  if guiPumpStarted:
    for queued in popPumpEvents():
      if queued.type == EVENT_QUIT:
        app.stop()
      if queued.type == EVENT_DROP_FILE:
        if not queued.drop.data.isNil:
          queueDroppedFile($queued.drop.data, queued.drop.x, queued.drop.y)
          freeSharedText(queued.drop.data)
      if queued.type == EVENT_TEXT_INPUT:
        freeSharedText(queued.text.text)
    return
  var event: Event
  while pollEvent(event):
    if event.type == EVENT_QUIT:
      app.stop()
    if event.type == EVENT_DROP_FILE:
      if not event.drop.data.isNil:
        queueDroppedFile($event.drop.data, event.drop.x, event.drop.y)
      event.drop.data = nil
    if event.type in [EVENT_KEY_DOWN, EVENT_KEY_UP]:
      let (k, found) = keyOfScancode(event.key.scancode)
      if found:
        handleActionKey(k, event.type == EVENT_KEY_DOWN,
                        event.type == EVENT_KEY_DOWN and event.key.repeat)
    if event.type in [EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP]:
      handleActionMouseSdl(event.button.button,
                           event.type == EVENT_MOUSE_BUTTON_DOWN)
    if event.type == EVENT_GAMEPAD_ADDED:
      handlePadAdded(int(event.gdevice.which))
    if event.type == EVENT_GAMEPAD_REMOVED:
      handlePadRemoved(int(event.gdevice.which))
    if event.type in [EVENT_GAMEPAD_BUTTON_DOWN, EVENT_GAMEPAD_BUTTON_UP]:
      handleActionPadButtonSdl(event.gbutton.button, event.gbutton.down,
                               int(event.gbutton.which))
    if event.type == EVENT_GAMEPAD_AXIS_MOTION:
      handleActionPadAxisSdl(event.gaxis.axis, event.gaxis.value,
                             int(event.gaxis.which))

const
  GuiFallbackSize = vec2(1280.0'f32, 720.0'f32)
  GuiDefaultFont = staticRead("../../assets/fonts/inter/Inter-Regular.ttf")
  GuiCodeFont = staticRead("../../assets/fonts/liberation-mono/LiberationMono-Regular.ttf")
  GuiSymbolFont = staticRead("../../assets/fonts/dejavu/DejaVuSans-Symbols.ttf")
  GuiIconFont = staticRead("../../assets/fonts/lucide/lucide.ttf")

var
  guiActive* = true
  guiLastScene: EllipseScene = InvalidScene
  guiOverlayOnly = false
  guiExternalOnly = false
  guiForcePresent = false
  guiPaintedCanvas = false
  guiCanvas: Canvas
  guiCanvasSize: (int, int)
  guiCanvasPixelScale: float32
  guiDrawable: Vec2
  guiPaintedExtent: Vec2
  guiBlockedBuiltExtent: Vec2
  guiResizeEvents: int
  guiLastLogicalChangeTicks: int64
  guiLastPresentTicks*: int64
  guiSkipPresentUntil: int64
  guiPresentIntervalNs: int64 = 8_000_000
  guiPresentBlocked*: bool
  guiResizeInFlight: bool
  guiLastPresentWinW*, guiLastPresentWinH*: float32
  guiBlockedBuilt: bool
  guiBlockedBuiltSize: Vec2
  guiDirectWindow: bool
  guiResizedThisFrame: bool
  guiWindowSize* = GuiFallbackSize

proc setGuiDirectToWindow*(on: bool) =
  guiDirectWindow = on

proc guiViewport(): bumpy.Rect =
  rect(0, 0, guiWindowSize.x, guiWindowSize.y)

proc refreshGuiWindowSize(artist: Artist2D) =
  try:
    let size = artist.windowSize()
    if size.x > 0 and size.y > 0:
      guiWindowSize = size
  except CatchableError:
    discard

proc presentGuiCanvas(artist: Artist2D; ui: var WidgetUi) =
  artist.presentPixelCanvas(guiCanvas, guiPaintedExtent, guiCanvasPixelScale,
    ui.theme.background)
  ui.drawDebugOverlay(artist, guiViewport())

proc drawGuiOverlayOnly*(ui: var WidgetUi; app: Application; artist: Artist2D) =
  if streamMode: return
  if guiOverlayOnly:
    guiOverlayOnly = false
    artist.beginFrame()
    if guiDirectWindow:
      ui.gui.replayResolvedWindow(artist, some(ui.theme.background), guiPaintedExtent)
      ui.drawDebugOverlay(artist, guiViewport())
    else:
      presentGuiCanvas(artist, ui)
    if not artist.endFrame() or artist.lastFrameStats.windowExtentChanged:
      ui.retryDebugOverlay(getMonoTime().ticks)
  if guiExternalOnly:
    guiExternalOnly = false
    ui.renderExternalOverlays(artist, app.window)

proc recordGuiPresent*(ui: var WidgetUi; artist: Artist2D; now: int64) =
  let stats = artist.lastFrameStats
  if streamMode: return
  if stats.windowExtentChanged:
    ui.gui.requestFrame()
  elif stats.swapW > 0 and stats.swapH > 0:
    ui.gui.runtime.noteUiPresent(now)

proc retryGuiPresent*(ui: var WidgetUi) =
  if guiPaintedCanvas: ui.gui.runtime.restorePaintDamage()

proc roundUpCanvas(v: int): int = ((max(1, v) + 255) div 256) * 256

proc canvasTarget(needed: int): int =
  roundUpCanvas(needed + max(256, needed div 4))

proc drawableScale(size: (int, int); window: Vec2): float32 =
  if window.x <= 0 or window.y <= 0: 1'f32
  else: min(size[0].float32 / window.x, size[1].float32 / window.y)

proc updateGuiExtent(ui: var WidgetUi; artist: Artist2D) =
  let oldWindowSize = guiWindowSize
  let oldDrawable = guiDrawable
  refreshGuiWindowSize(artist)
  try:
    let drawable = artist.drawableSize()
    if drawable.x > 0 and drawable.y > 0:
      guiDrawable = drawable
  except CatchableError:
    discard
  if guiDrawable.x <= 0 or guiDrawable.y <= 0:
    guiDrawable = guiWindowSize
  guiDiagnostics.drawable = (int(guiDrawable.x), int(guiDrawable.y))
  if guiWindowSize != oldWindowSize or guiDrawable != oldDrawable:
    guiResizedThisFrame = true
    guiLastLogicalChangeTicks = getMonoTime().ticks
    guiResizeInFlight = true
    ui.gui.requestFrame()
  # Allow for the drawable's integer rounding without re-rasterizing fonts
  # as a fractional-scale window grows and shrinks by a point.
  let scale = drawableScale(guiDiagnostics.drawable, guiWindowSize)
  let tolerance = 1'f32 / max(1'f32, min(guiWindowSize.x, guiWindowSize.y))
  if guiCanvasPixelScale <= 0 or abs(scale - guiCanvasPixelScale) > tolerance:
    guiCanvasPixelScale = scale
    ui.gui.runtime.canvasScale = scale
    ui.gui.damageAll()
    ui.gui.requestFrame()

proc ensureGuiCanvas(ui: var WidgetUi; artist: Artist2D) =
  if guiDirectWindow: return
  let w = int(ceil(max(guiDrawable.x, guiWindowSize.x * guiCanvasPixelScale)))
  let h = int(ceil(max(guiDrawable.y, guiWindowSize.y * guiCanvasPixelScale)))
  if guiCanvas != nil and w <= guiCanvasSize[0] and h <= guiCanvasSize[1]: return
  guiCanvasSize = (max(guiCanvasSize[0], canvasTarget(w)),
                   max(guiCanvasSize[1], canvasTarget(h)))
  if guiCanvas == nil:
    guiCanvas = artist.createCanvas(guiCanvasSize[0], guiCanvasSize[1], Nearest)
  else:
    artist.resize(guiCanvas, guiCanvasSize[0], guiCanvasSize[1])
  ui.gui.damageAll()
  guiDiagnostics.reallocThisFrame = true

proc updatePresentInterval(window: Window) =
  let displayMode = getCurrentDisplayMode(getDisplayForWindow(window))
  if displayMode != nil and displayMode.refresh_rate > 0:
    guiPresentIntervalNs = int64(1_000_000_000.0 / displayMode.refresh_rate.float64)

proc waitTimeout(ui: var WidgetUi): int32 =
  if guiPresentBlocked: return 1
  if ui.gui.frameWanted():
    let now = getMonoTime().ticks
    if guiSkipPresentUntil > now:
      return int32(min((guiSkipPresentUntil - now + 999_999) div 1_000_000,
        int64(high(int32))))
    return 0
  let now = getMonoTime().ticks
  let overlay = ui.debugOverlayWake(now)
  var next = ui.gui.nextWake()
  if overlay.isSome and (next.isNone or overlay.get < next.get):
    next = overlay
  var wait = -1'i32
  if next.isSome:
    let remaining = next.get - now
    wait = if remaining <= 0: 0'i32
           else: int32(min((remaining + 999_999) div 1_000_000,
             int64(high(int32))))
  if guiResizeInFlight:
    let cap = int32(max(1'i64, guiPresentIntervalNs div 1_000_000))
    if wait < 0 or wait > cap: wait = cap
  if ui.externalOverlays.overlayActive:
    if wait < 0 or wait > 8: wait = 8
  wait

proc printGuiTiming(artist: Artist2D; ui: var WidgetUi) =
  let info = ResizeInfo(resized: guiResizedThisFrame,
    windowSize: guiWindowSize, canvasSize: guiCanvasSize,
    canvasScale: ui.gui.runtime.canvasScale,
    fullPaint: ui.gui.runtime.lastPaintFull,
    fontFlushes: if ui.font != nil: ui.font.flushes else: 0)
  if guiDiagnostics.printResize(artist, info):
    guiResizedThisFrame = false
    if ui.font != nil: ui.font.flushes = 0

proc eventPump() {.thread.} =
  var ev: Event
  while true:
    lockMutex(guiPumpMutex)
    let stopping = guiPumpStop
    unlockMutex(guiPumpMutex)
    if stopping: break
    if waitEventTimeout(ev, 16):
      while true:
        var textCopy: cstring = nil
        if ev.type == EVENT_TEXT_INPUT:
          textCopy = dupSharedText(ev.text.text)
          ev.text.text = nil
        var dropCopy: cstring = nil
        if ev.type == EVENT_DROP_FILE:
          dropCopy = dupSharedText(ev.drop.data)
          ev.drop.data = nil
        elif ev.type == EVENT_DROP_TEXT:
          ev.drop.data = nil
        lockMutex(guiPumpMutex)
        if guiPumpLen == GuiPumpCapacity:
          if guiPumpBuf[guiPumpHead].type == EVENT_TEXT_INPUT:
            freeSharedText(dequeuePumpTextLocked())
          if guiPumpBuf[guiPumpHead].type == EVENT_DROP_FILE:
            freeSharedText(dequeuePumpDropLocked())
          guiPumpHead = (guiPumpHead + 1) mod GuiPumpCapacity
        else:
          inc guiPumpLen
        if ev.type == EVENT_TEXT_INPUT:
          enqueuePumpTextLocked(textCopy)
        if ev.type == EVENT_DROP_FILE:
          enqueuePumpDropLocked(dropCopy)
        guiPumpBuf[guiPumpTail] = ev
        guiPumpTail = (guiPumpTail + 1) mod GuiPumpCapacity
        unlockMutex(guiPumpMutex)
        signalCondition(guiPumpCond)
        if not pollEvent(ev): break

proc popPumpEvents(): seq[Event] =
  lockMutex(guiPumpMutex)
  result = newSeq[Event](guiPumpLen)
  for i in 0 ..< guiPumpLen:
    result[i] = guiPumpBuf[(guiPumpHead + i) mod GuiPumpCapacity]
    if result[i].type == EVENT_TEXT_INPUT:
      result[i].text.text = takePumpTextLocked()
    if result[i].type == EVENT_DROP_FILE:
      result[i].drop.data = takePumpDropLocked()
  guiPumpHead = 0
  guiPumpTail = 0
  guiPumpLen = 0
  unlockMutex(guiPumpMutex)

proc startEventPump() =
  if guiPumpStarted: return
  guiPumpStarted = true
  guiPumpMutex = createMutex()
  guiPumpCond = createCondition()
  guiPumpBuf = cast[ptr UncheckedArray[Event]](allocShared0(
    GuiPumpCapacity * sizeof(Event)))
  guiPumpTextBuf = cast[ptr UncheckedArray[ptr byte]](allocShared0(
    GuiPumpTextCapacity * sizeof(ptr byte)))
  guiPumpDropBuf = cast[ptr UncheckedArray[ptr byte]](allocShared0(
    GuiPumpTextCapacity * sizeof(ptr byte)))
  guiPumpTextHead = 0
  guiPumpTextTail = 0
  guiPumpTextLen = 0
  guiPumpHead = 0
  guiPumpTail = 0
  guiPumpLen = 0
  guiPumpStop = false
  createThread(guiPumpThread, eventPump)

proc stopEventPump*() =
  destroyCursors()
  stopFdWatch()
  if not guiPumpStarted: return
  lockMutex(guiPumpMutex)
  guiPumpStop = true
  unlockMutex(guiPumpMutex)
  broadcastCondition(guiPumpCond)
  joinThread(guiPumpThread)
  lockMutex(guiPumpMutex)
  for i in 0 ..< guiPumpTextLen:
    freeSharedText(cast[cstring](guiPumpTextBuf[
      (guiPumpTextHead + i) mod GuiPumpTextCapacity]))
  guiPumpTextLen = 0
  for i in 0 ..< guiPumpDropLen:
    freeSharedText(cast[cstring](guiPumpDropBuf[
      (guiPumpDropHead + i) mod GuiPumpTextCapacity]))
  guiPumpDropLen = 0
  guiPumpTextHead = 0
  guiPumpTextTail = 0
  unlockMutex(guiPumpMutex)
  guiPumpStarted = false
  guiPumpStop = false

plugin GUI:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiLoad.} =
    if app.headless: return
    ui.externalOverlays.enabled = true
    ui.externalOverlays.parentWindow = app.window
    activateCursors()
    when not defined(windows): startEventPump()
    if ui.font == nil:
      ui.font = artist.loadWidgetFontData(GuiDefaultFont,
        fallbacks = [GuiSymbolFont], icons = [GuiIconFont])
    if ui.codeFont.isNil:
      ui.codeFont = artist.loadWidgetFontData(GuiCodeFont,
        fallbacks = [GuiSymbolFont])
    if ui.theme == WidgetTheme():
      ui.theme = darkWidgets()
    if ui.tipDelay == initDuration(milliseconds = 0):
      ui.tipDelay = DefaultTipDelay
    updatePresentInterval(app.window)
    discard startTextInput(app.window)
    if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
      ui.gui.debug = true

  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D, root: var WidgetNode, scenes: SceneStack) {.order: EllipseGuiUpdate.} =
    if app.headless: return
    let currentScene = scenes.currentScene()
    if currentScene != guiLastScene:
      guiLastScene = currentScene
      ui.gui.damageAll()
      ## slots keyed by parent+name+occurrence: reuse would replay previous
      ## scene's segment (menu title in editor toolbar). invalidate all once.
      ui.gui.invalidateAll()
      ui.gui.requestFrame()
    when not defined(windows):
      if not guiPumpStarted: startEventPump()
    clearGuiEdges(uiInput)
    beginActionFrame()
    guiResizeEvents = 0
    var changed = false
    var event: Event
    let timeout = ui.waitTimeout()
    guiDiagnostics.beginUpdate(timeout)
    let waitStart = getMonoTime().ticks
    var pendingEvents: seq[Event]
    when defined(windows):
      # Win32 messages must be pumped by the thread that owns the HWND.
      let ready = if timeout == 0: pollEvent(event) else: waitEventTimeout(event, timeout)
      if ready:
        while true:
          if event.type == EVENT_TEXT_INPUT:
            event.text.text = dupSharedText(event.text.text)
          if event.type == EVENT_DROP_FILE:
            event.drop.data = dupSharedText(event.drop.data)
          elif event.type == EVENT_DROP_TEXT:
            event.drop.data = nil
          pendingEvents.add event
          if not pollEvent(event): break
    else:
      lockMutex(guiPumpMutex)
      while guiPumpLen == 0 and timeout != 0:
        let beforeWait = getMonoTime().ticks
        if timeout < 0:
          waitCondition(guiPumpCond, guiPumpMutex)
        else:
          let leftMs = timeout - int32((beforeWait - waitStart) div 1_000_000)
          if leftMs <= 0: break
          discard waitConditionTimeout(guiPumpCond, guiPumpMutex, leftMs)
        let waitedUs = (getMonoTime().ticks - beforeWait) div 1000
        if waitedUs > guiDiagnostics.maxPollUs: guiDiagnostics.maxPollUs = waitedUs
        if waitedUs > 16_000: inc guiDiagnostics.slowPolls
        inc guiDiagnostics.polls
      pendingEvents = newSeq[Event](guiPumpLen)
      for i in 0 ..< guiPumpLen:
        pendingEvents[i] = guiPumpBuf[(guiPumpHead + i) mod GuiPumpCapacity]
        if pendingEvents[i].type == EVENT_TEXT_INPUT:
          pendingEvents[i].text.text = takePumpTextLocked()
        if pendingEvents[i].type == EVENT_DROP_FILE:
          pendingEvents[i].drop.data = takePumpDropLocked()
      guiPumpHead = 0
      guiPumpTail = 0
      guiPumpLen = 0
      unlockMutex(guiPumpMutex)
    guiDiagnostics.waitNs = if timeout != 0: getMonoTime().ticks - waitStart else: 0
    let drainStart = getMonoTime().ticks
    var parentPointerChanged = false
    for queuedEvent in pendingEvents:
      event = queuedEvent
      if event.isPointerEvent: parentPointerChanged = true
      if event.isDisplayChange and ui.externalOverlays.overlayActive:
        ui.externalOverlays.displaysChanged = true
        changed = true
      if event.type == EVENT_WINDOW_DISPLAY_CHANGED and
          event.window.windowID == getWindowID(app.window):
        updatePresentInterval(app.window)
      if event.type in [EVENT_WINDOW_MOVED, EVENT_WINDOW_DISPLAY_CHANGED] and
          ui.externalOverlays.overlayActive:
        if event.type == EVENT_WINDOW_DISPLAY_CHANGED:
          ui.externalOverlays.displaysChanged = true
        changed = true
      if guiDiagnostics.enabled():
        guiDiagnostics.noteEvent(event)
      case event.type
      of EVENT_QUIT:
        app.stop()
        changed = true
      of EVENT_WINDOW_CLOSE_REQUESTED:
        if event.window.windowID == getWindowID(app.window):
          app.stop()
        changed = true
      of EVENT_KEY_DOWN, EVENT_KEY_UP:
        if event.key.scancode == SCANCODE_F12 and event.key.windowID == getWindowID(app.window):
          if event.type == EVENT_KEY_DOWN and not event.key.repeat:
            ui.gui.debug = not ui.gui.debug
        else: discard applySdlEvent(uiInput, event, getWindowID(app.window))
      of EVENT_WINDOW_MOUSE_ENTER:
        if event.window.windowID == getWindowID(app.window):
          cursorPointerEntered()
          discard applySdlEvent(uiInput, event, getWindowID(app.window))
      of EVENT_WINDOW_MOUSE_LEAVE:
        if event.window.windowID == getWindowID(app.window):
          cursorPointerLeft()
          discard applySdlEvent(uiInput, event, getWindowID(app.window))
      of EVENT_WINDOW_EXPOSED:
        if event.window.windowID == getWindowID(app.window):
          if guiDirectWindow or guiCanvas == nil: ui.gui.damageAll()
          ui.gui.requestFrame()
          changed = true
      of EVENT_WINDOW_RESIZED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
        if event.window.windowID == getWindowID(app.window):
          inc guiResizeEvents
          ui.gui.requestFrame()
          changed = true
      of EVENT_DROP_FILE:
        if not event.drop.data.isNil:
          queueDroppedFile($event.drop.data, event.drop.x, event.drop.y)
          freeSharedText(event.drop.data)
          event.drop.data = nil
        changed = true
      of EVENT_DROP_TEXT:
        changed = true
      of EVENT_USER:
        if event.user.code == FdWakeCode:
          runReadyFds()
        else:
          changed = true
      else:
        discard applySdlEvent(uiInput, event, getWindowID(app.window))
      if event.type == EVENT_TEXT_INPUT:
        freeSharedText(event.text.text)
        event.text.text = nil
    guiDiagnostics.finishDrain(getMonoTime().ticks - drainStart)
    let stageStart = getMonoTime().ticks
    ui.updateGuiExtent(artist)
    let ensureDone = getMonoTime().ticks
    guiDiagnostics.ensureNs = ensureDone - stageStart
    var effectiveInput = uiInput
    let overlayChanged = ui.pollExternalOverlays(effectiveInput, parentPointerChanged)
    ui.routeInput(effectiveInput)
    syncCursor(ui)
    if guiDiagnostics.enabled():
      guiDiagnostics.stageEventNs = getMonoTime().ticks - stageStart
      guiDiagnostics.routeNs = getMonoTime().ticks - ensureDone
    if guiResizeInFlight and
        getMonoTime().ticks - guiLastLogicalChangeTicks > 120_000_000:
      guiResizeInFlight = false
    let now = getMonoTime().ticks
    let workWanted = ui.gui.frameWanted()
    guiForcePresent = guiPresentBlocked or guiResizedThisFrame or
      (guiResizeInFlight and guiLastPresentTicks > 0 and
        now - guiLastPresentTicks > 250_000_000)
    guiActive = changed or overlayChanged or workWanted or guiForcePresent
    ## During a resize drag, present at most once per display
    ## refresh (mailbox swapchain: stale presents are dropped by the
    ## compositor, so cadence is the only limiter) phase-locked to
    ## the last present. The old 2x-interval rule capped drag
    ## updates at refresh/2 - visibly steppy against the pointer.
    if guiActive and not overlayChanged and (guiResizeEvents > 0 or guiResizedThisFrame) and
        guiLastPresentTicks > 0:
      let now = getMonoTime().ticks
      let settled = now - guiLastLogicalChangeTicks > 120_000_000
      let heartbeat = now - guiLastPresentTicks > 250_000_000
      let tooSoon = now < guiLastPresentTicks + guiPresentIntervalNs
      if not settled and not heartbeat and tooSoon:
        guiActive = false
        guiSkipPresentUntil = guiLastPresentTicks + guiPresentIntervalNs
        inc guiDiagnostics.skippedSincePrint
    guiOverlayOnly = not guiResizedThisFrame and not guiPresentBlocked and
      guiPaintedExtent.x > 0 and ui.debugOverlayDue(now)
    guiExternalOnly = false
    ## Present-blocked retry: the frame is already built and painted
    ## into the canvas. Re-presenting it must not rebuild the whole
    ## tree on every 1ms poll while the swapchain refuses (post-
    ## resize acquire failures during a drag did exactly that).
    if not guiPresentBlocked or changed or overlayChanged or workWanted or
        guiWindowSize != guiBlockedBuiltSize or guiDrawable != guiBlockedBuiltExtent:
      guiBlockedBuilt = false
    let retryPresent = guiPresentBlocked and guiBlockedBuilt
    if guiActive and not app.stopped and not retryPresent:
      ui.ensureGuiCanvas(artist)
      root = WidgetNode()
      let beginStart = getMonoTime().ticks
      ui.beginWidgets(guiViewport(), guiViewport(), effectiveInput)
      guiBlockedBuilt = true
      guiBlockedBuiltSize = guiWindowSize
      guiBlockedBuiltExtent = guiDrawable
      if guiDiagnostics.enabled():
        guiDiagnostics.afterBeginTicks = getMonoTime().ticks
        guiDiagnostics.stageBeginNs = guiDiagnostics.afterBeginTicks - beginStart

  proc draw*(ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiDraw.} =
    if streamMode: return
    guiPaintedCanvas = false
    syncCursor(ui)
    let requested = ui.gui.takePresent()
    if not (requested or guiForcePresent or ui.gui.runtime.hasDamage() or
            artist.hasDrawWork()):
      guiActive = false
      guiExternalOnly = ui.externalOverlays.overlayActive
      return
    let bg = ui.theme.background
    let paintStart = getMonoTime().ticks
    let background = if bg.a >= 1: some(bg) else: none(chroma.Color)
    guiPaintedExtent = guiDrawable
    if guiDirectWindow:
      discard ui.gui.paintResolvedWindow(artist, background, guiPaintedExtent)
    else:
      guiPaintedCanvas = ui.gui.paintResolvedDamage(artist, guiCanvas, background)
    if guiDiagnostics.enabled(): guiDiagnostics.stagePaintNs = getMonoTime().ticks - paintStart
    if guiDirectWindow:
      ui.drawDebugOverlay(artist, guiViewport())
      printGuiTiming(artist, ui)
      guiResizedThisFrame = false
    elif guiCanvas != nil:
      presentGuiCanvas(artist, ui)
      printGuiTiming(artist, ui)
      ## "resized since last present" - must clear on every present,
      ## not only under timing diagnostics (printGuiTiming's reset),
      ## or the drag throttle sticks on for every later frame
      guiResizedThisFrame = false
    else:
      guiActive = false

  proc afterPresent*(app: Application, ui: var WidgetUi, artist: Artist2D) =
    ui.renderExternalOverlays(artist, app.window)

  proc unload*(ui: var WidgetUi, artist: Artist2D) {.order: EllipseGuiUnload.} =
    ui.externalOverlays.closeOverlays(artist)
