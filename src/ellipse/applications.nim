import std/[macros, macrocache, math, monotimes, options, os, times]
import sdl3
import plugnim
import nifkit

import ./ui/widgets/[context, popups, debugOverlay]
import ./drawing/artist2d
import ./benchmarking/guiTiming
import ./input/sdlKeyEvents
import ./profiles/gameProfiles
import ./appdata/applicationData

export plugnim, artist2d, context, gameProfiles, applicationData, nifkit

type
  SDLApplication* = object
    window: Window
    artist: Artist2D
    videoInitialized: bool

  ApplicationState* = enum
    Stopped
    Running
    Paused
    
  ApplicationConfig* = object
    applicationId*: string
    title*: string
    size*: Vec2

  Application* = object
    state: ApplicationState
    sdlApplication: SDLApplication

  IsApplication* = concept t
    t.state is ApplicationState

proc state*(app: Application): ApplicationState = app.state

proc stopped*[T: IsApplication](self: T): bool =
  result = self.state == Stopped
proc stop*[T: IsApplication](self: var T) =
  self.state = Stopped

proc running*[T: IsApplication](self: T): bool =
  result = self.state == Running
proc start*[T: IsApplication](self: var T) =
  self.state = Running

proc paused*[T: IsApplication](self: T): bool =
  result = self.state == Paused
proc pause*[T: IsApplication](self: var T) =
  self.state = Paused

proc `=destroy`(sdl: SDLApplication) =
  sdl.artist.close()
  if sdl.window != nil:
    destroyWindow(sdl.window)
  if sdl.videoInitialized:
    quitSubSystem(INIT_VIDEO)
    sdl3.quit()

proc `=copy`(a: var SDLApplication, b: SDLApplication) {.error.}
proc `=copy`(a: var Application, b: Application) {.error.}

proc artist2D*(app: Application): Artist2D = app.sdlApplication.artist

proc setWindowTitle*(app: Application; title: string): bool =
  sdl3.setWindowTitle(app.sdlApplication.window, title.cstring)

proc setClipboardText*(text: string): bool =
  sdl3.setClipboardText(text.cstring)

proc getClipboardText*(): string =
  ## The clipboard's text, or "" when it holds none. SDL hands back a
  ## freshly allocated string; it is freed here.
  if not sdl3.hasClipboardText(): return ""
  let raw = sdl3.getClipboardText()
  if raw == nil: return ""
  result = $raw
  sdlFree(raw)

proc hasClipboardText*(): bool = sdl3.hasClipboardText()

proc systemThemeIsLight*(): bool =
  sdl3.getSystemTheme() == SYSTEM_THEME_LIGHT

proc createApplication*(config: ApplicationConfig): Application {.raises: [SDLError, SerializationError].} =
  if config.applicationId.len == 0:
    raise newSerializationError(seInvalidName, "ApplicationConfig.applicationId must not be empty")
  var app: Application
  if not initSubSystem(INIT_VIDEO):
    raise SDLError.newException("Could not initialize SDL: " & $getError())
  app.sdlApplication.videoInitialized = true
  app.sdlApplication.window = createWindow(config.title.cstring,
    cint(config.size.x), cint(config.size.y),
    WINDOW_RESIZABLE or WINDOW_HIGH_PIXEL_DENSITY)
  if app.sdlApplication.window == nil: failSDL("Create 2D window")
  app.sdlApplication.artist = createArtist2D(app.sdlApplication.window)
  result = move(app)

proc popPumpEvents(): seq[Event]

const guiPumpCapacity = 4096

var
  guiPumpBuf: ptr UncheckedArray[Event]
  guiPumpHead, guiPumpTail, guiPumpLen: int
  guiPumpMutex: SdlMutex
  guiPumpCond: SdlCondition
  guiPumpStop: bool
  guiPumpStarted: bool
  guiPumpThread: Thread[void]

proc processEvents*(app: var Application) =
  if guiPumpStarted:
    for queued in popPumpEvents():
      if queued.type == EVENT_QUIT:
        app.stop()
    return
  var event: Event
  while pollEvent(event):
    if event.type == EVENT_QUIT:
      app.stop()

proc beginDraw*(app: Application) = app.artist2D.beginFrame()

proc endDraw*(app: Application): bool {.discardable.} = app.artist2D.endFrame()

macro dispatchPluginHook(name: static[string]): untyped =
  newCall(bindSym"generatePluginFunctionCalls", ident(name))

const
  GameStates = CacheSeq"GameStates"

macro applicationStates*(blk) =
  for b in blk:
    GameStates.add b

macro generateApplicationStates*() =
  var nodes = nnkStmtList.newTree()
  for a in GameStates:
    nodes.add a
  nodes

const
  GuiFallbackSize = vec2(1280.0'f32, 720.0'f32)
  GuiDefaultFont = staticRead("../../assets/fonts/inter/Inter-Regular.ttf")
  GuiSymbolFont = staticRead("../../assets/fonts/dejavu/DejaVuSans-Symbols.ttf")

var
  guiActive = true
  guiOverlayOnly = false
  guiCanvas: Canvas
  guiCanvasSize: (int, int)
  guiCanvasPixelScale: float32
  guiResizeEvents: int
  guiLastLogicalChangeTicks: int64
  guiLastWakeTicks: int64
  guiLastPresentTicks: int64
  guiSkipPresentUntil: int64
  guiPresentIntervalNs: int64 = 8_000_000
  guiPresentBlocked: bool
  guiResizeInFlight: bool
  guiLastPresentWinW, guiLastPresentWinH: float32
  guiDirectWindow: bool
  guiResizedThisFrame: bool
  ## Last known window size in points. GUI logical coordinates are window
  ## points, decoupled from the game's scaling: layout always gets the
  ## full window, whatever letterboxing the game pass uses underneath.
  guiWindowSize = GuiFallbackSize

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
  artist.setTarget(nil, none(chroma.Color), some(guiWindowSize), some(Stretch))
  let scale = ui.gui.runtime.canvasScale
  if scale > 0:
    let canvasSize = guiCanvas.size
    let region = rect(0, 0, min(canvasSize.x, guiWindowSize.x * scale),
      min(canvasSize.y, guiWindowSize.y * scale))
    artist.draw(guiCanvas.texture.sprite(region), guiViewport())
  else:
    artist.draw(guiCanvas, guiViewport())
  ui.drawDebugOverlay(artist, guiViewport())

proc clearGuiEdges(input: var WidgetInput) =
  input.pressed = none(Vec2)
  input.wheel = vec2(0, 0)
  input.keys.setLen(0)
  input.released.setLen(0)

proc readGuiInput(app: Application; input: var WidgetInput; event: Event): bool =
  let target = getWindowID(app.sdlApplication.window)
  template point(x, y: float32): Vec2 = vec2(x, y)
  case event.type
  of EVENT_MOUSE_MOTION:
    if event.motion.windowID == target:
      input.pointer = point(event.motion.x, event.motion.y)
      return true
  of EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP:
    if event.button.windowID == target and event.button.button == BUTTON_LEFT:
      let location = point(event.button.x, event.button.y)
      input.pointer = location
      input.held = event.type == EVENT_MOUSE_BUTTON_DOWN
      if input.held: input.pressed = some(location)
      return true
  of EVENT_MOUSE_WHEEL:
    if event.wheel.windowID == target:
      let direction = if event.wheel.direction == MOUSEWHEEL_FLIPPED: -1'f32 else: 1'f32
      input.pointer = point(event.wheel.mouse_x, event.wheel.mouse_y)
      input.wheel += vec2(event.wheel.x, event.wheel.y) * direction
      return true
  of EVENT_WINDOW_FOCUS_LOST:
    if event.window.windowID == target:
      input.held = false
      return true
  of EVENT_TEXT_INPUT:
    if event.text.windowID == target and not event.text.text.isNil:
      let text = $event.text.text
      if text.len > 0:
        input.keys.add KeyEvent(kind: Text, text: text)
      return true
  of EVENT_KEY_DOWN:
    if event.key.windowID == target:
      let ev = keyEventFor(event.key.scancode, event.key.mod)
      if ev.kind != None:
        input.keys.add ev
      return true
  of EVENT_KEY_UP:
    if event.key.windowID == target:
      let ev = keyEventFor(event.key.scancode, event.key.mod)
      if ev.kind != None:
        input.released.add ev
      return true
  else: discard

proc roundUpCanvas(v: int): int = ((max(1, v) + 255) div 256) * 256

proc canvasTarget(needed: int): int =
  roundUpCanvas(needed + max(256, needed div 4))

proc drawableScale(size: (int, int); window: Vec2): float32 =
  if window.x <= 0 or window.y <= 0: 1'f32
  else: min(size[0].float32 / window.x, size[1].float32 / window.y)

proc ensureGuiCanvas(ui: var WidgetUi; artist: Artist2D; app: Application) =
  let oldWindowSize = guiWindowSize
  refreshGuiWindowSize(artist)
  var needed = guiCanvasSize
  try:
    let drawable = artist.drawableSize()
    if drawable.x > 0 and drawable.y > 0:
      needed = (int(drawable.x), int(drawable.y))
  except CatchableError:
    discard
  if needed == (0, 0):
    needed = (max(1, int(ceil(guiWindowSize.x))),
              max(1, int(ceil(guiWindowSize.y))))
  guiDiagnostics.drawable = needed
  let logicalChanged = guiWindowSize != oldWindowSize
  let nowTicks = getMonoTime().ticks
  if logicalChanged:
    guiResizedThisFrame = true
    guiLastLogicalChangeTicks = nowTicks
    guiResizeInFlight = true
  if guiCanvas == nil:
    let size = (canvasTarget(needed[0]), canvasTarget(needed[1]))
    guiCanvas = artist.createCanvas(size[0], size[1])
    guiCanvasSize = size
    guiCanvasPixelScale = drawableScale(needed, guiWindowSize)
    ui.gui.runtime.canvasScale = guiCanvasPixelScale
    ui.gui.damageAll()
    ui.gui.requestFrame()
    return
  let ratio = drawableScale(needed, guiWindowSize)
  let ratioChanged = guiCanvasPixelScale <= 0 or
    abs(ratio - guiCanvasPixelScale) > 0.1'f32 * guiCanvasPixelScale
  let outgrown = needed[0] > guiCanvasSize[0] or needed[1] > guiCanvasSize[1]
  let deferGrow = outgrown and not ratioChanged and
    guiLastLogicalChangeTicks > 0 and
    nowTicks - guiLastLogicalChangeTicks < 150_000_000
  if deferGrow:
    if nowTicks - guiLastWakeTicks >= 140_000_000:
      guiLastWakeTicks = nowTicks
      ui.gui.wakeIn(initDuration(milliseconds = 160))
    ui.gui.requestFrame()
  elif outgrown or ratioChanged:
    var size = (max(guiCanvasSize[0], canvasTarget(needed[0])),
                max(guiCanvasSize[1], canvasTarget(needed[1])))
    if ratioChanged and not outgrown:
      size = (canvasTarget(needed[0]), canvasTarget(needed[1]))
    artist.resize(guiCanvas, size[0], size[1])
    guiCanvasSize = size
    guiCanvasPixelScale = ratio
    ui.gui.runtime.canvasScale = guiCanvasPixelScale
    ui.gui.damageAll()
    ui.gui.requestFrame()
    guiResizedThisFrame = true
    guiDiagnostics.reallocThisFrame = true
  elif logicalChanged:
    ui.gui.requestFrame()

proc waitTimeout(ui: var WidgetUi): int32 =
  if guiPresentBlocked: return 1
  if ui.gui.frameWanted():
    let now = getMonoTime().ticks
    if guiSkipPresentUntil > now:
      return int32(min((guiSkipPresentUntil - now + 999_999) div 1_000_000,
        int64(high(int32))))
    return 0
  let overlay = if ui.debugOverlayLive: 16'i32 else: -1'i32
  let next = ui.gui.nextWake()
  var wait = overlay
  if next.isSome:
    let remaining = next.get - getMonoTime().ticks
    wait = if remaining <= 0: 0'i32
           else: int32(min((remaining + 999_999) div 1_000_000,
             int64(high(int32))))
    if overlay >= 0: wait = min(wait, overlay)
  if guiResizeInFlight:
    let cap = int32(max(1'i64, guiPresentIntervalNs div 1_000_000))
    if wait < 0 or wait > cap: wait = cap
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
        lockMutex(guiPumpMutex)
        if guiPumpLen == guiPumpCapacity:
          guiPumpHead = (guiPumpHead + 1) mod guiPumpCapacity
        else:
          inc guiPumpLen
        guiPumpBuf[guiPumpTail] = ev
        guiPumpTail = (guiPumpTail + 1) mod guiPumpCapacity
        unlockMutex(guiPumpMutex)
        signalCondition(guiPumpCond)
        if not pollEvent(ev): break

proc popPumpEvents(): seq[Event] =
  lockMutex(guiPumpMutex)
  result = newSeq[Event](guiPumpLen)
  for i in 0 ..< guiPumpLen:
    result[i] = guiPumpBuf[(guiPumpHead + i) mod guiPumpCapacity]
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
    guiPumpCapacity * sizeof(Event)))
  createThread(guiPumpThread, eventPump)

proc stopEventPump() =
  if not guiPumpStarted: return
  lockMutex(guiPumpMutex)
  guiPumpStop = true
  unlockMutex(guiPumpMutex)
  broadcastCondition(guiPumpCond)

plugin Profiles:
  proc load*(profiles: var GameProfileManager, config: ApplicationConfig) {.order: -200.} =
    profiles = GameProfileManager.init(config.applicationId)

plugin AppData:
  proc load*(appData: var ApplicationDataManager, config: ApplicationConfig) {.order: -200.} =
    appData = ApplicationDataManager.init(config.applicationId)

plugin GUI:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: -100.} =
    startEventPump()
    if ui.font == nil:
      ui.font = artist.loadWidgetFontData(GuiDefaultFont, [GuiSymbolFont])
    if ui.theme == WidgetTheme():
      ui.theme = darkWidgets()
    let displayMode = getCurrentDisplayMode(
      getDisplayForWindow(app.sdlApplication.window))
    if displayMode != nil and displayMode.refresh_rate > 0:
      let interval = int64(1_000_000_000.0 / displayMode.refresh_rate.float64)
      guiPresentIntervalNs = clamp(interval, 4_000_000, 17_000_000)
    discard startTextInput(app.sdlApplication.window)
    if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
      ui.gui.debug = true

  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D, root: var WidgetNode) {.order: -100.} =
    if not guiPumpStarted: startEventPump()
    clearGuiEdges(uiInput)
    guiResizeEvents = 0
    var changed = false
    var event: Event
    let timeout = ui.waitTimeout()
    guiDiagnostics.beginUpdate(timeout)
    let waitStart = getMonoTime().ticks
    var pendingEvents: seq[Event]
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
      pendingEvents[i] = guiPumpBuf[(guiPumpHead + i) mod guiPumpCapacity]
    guiPumpHead = 0
    guiPumpTail = 0
    guiPumpLen = 0
    unlockMutex(guiPumpMutex)
    guiDiagnostics.waitNs = if timeout != 0: getMonoTime().ticks - waitStart else: 0
    let drainStart = getMonoTime().ticks
    for queuedEvent in pendingEvents:
      event = queuedEvent
      if guiDiagnostics.enabled():
        guiDiagnostics.noteEvent(event)
      case event.type
      of EVENT_QUIT:
        app.stop()
        changed = true
      of EVENT_WINDOW_CLOSE_REQUESTED:
        if event.window.windowID == getWindowID(app.sdlApplication.window):
          app.stop()
        changed = true
      of EVENT_KEY_DOWN:
        if event.key.scancode == SCANCODE_F12 and event.key.windowID == getWindowID(app.sdlApplication.window):
          ui.gui.debug = not ui.gui.debug
          changed = true
        else: discard readGuiInput(app, uiInput, event)
      of EVENT_WINDOW_EXPOSED:
        ui.gui.damageAll()
        ui.gui.requestFrame()
        changed = true
      of EVENT_WINDOW_RESIZED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
        inc guiResizeEvents
        ui.gui.requestFrame()
        changed = true
      else:
        discard readGuiInput(app, uiInput, event)
    guiDiagnostics.finishDrain(getMonoTime().ticks - drainStart)
    let stageStart = getMonoTime().ticks
    if guiDirectWindow:
      let oldWindowSize = guiWindowSize
      refreshGuiWindowSize(artist)
      if guiWindowSize != oldWindowSize:
        guiResizedThisFrame = true
        guiLastLogicalChangeTicks = getMonoTime().ticks
        guiResizeInFlight = true
      try:
        let drawable = artist.drawableSize()
        if drawable.x > 0 and drawable.y > 0:
          guiDiagnostics.drawable = (int(drawable.x), int(drawable.y))
      except CatchableError:
        discard
    else:
      ui.ensureGuiCanvas(artist, app)
    let ensureDone = getMonoTime().ticks
    guiDiagnostics.ensureNs = ensureDone - stageStart
    ui.routeInput(uiInput)
    if guiDiagnostics.enabled():
      guiDiagnostics.stageEventNs = getMonoTime().ticks - stageStart
      guiDiagnostics.routeNs = getMonoTime().ticks - ensureDone
    if guiResizeInFlight and
        getMonoTime().ticks - guiLastLogicalChangeTicks > 120_000_000:
      guiResizeInFlight = false
    guiActive = changed or ui.gui.frameWanted() or guiPresentBlocked or
      (guiResizeInFlight and guiLastPresentTicks > 0 and
        getMonoTime().ticks - guiLastPresentTicks > 250_000_000) or
      (guiDirectWindow and ui.debugOverlayLive)
    if guiActive and (guiResizeEvents > 0 or guiResizedThisFrame) and
        guiLastPresentTicks > 0:
      let now = getMonoTime().ticks
      let settled = now - guiLastLogicalChangeTicks > 120_000_000
      let heartbeat = now - guiLastPresentTicks > 250_000_000
      let smallDelta = abs(guiWindowSize.x - guiLastPresentWinW) < 4 and
        abs(guiWindowSize.y - guiLastPresentWinH) < 4
      let tooSoon = now < guiLastPresentTicks + 2 * guiPresentIntervalNs
      if not settled and not heartbeat and (tooSoon or smallDelta):
        guiActive = false
        guiSkipPresentUntil = max(guiLastPresentTicks +
          2 * guiPresentIntervalNs, now + guiPresentIntervalNs)
        inc guiDiagnostics.skippedSincePrint
    guiOverlayOnly = not guiActive and ui.debugOverlayLive and guiCanvas != nil
    if guiOverlayOnly and not app.stopped:
      artist.beginFrame()
      presentGuiCanvas(artist, ui)
      artist.endFrame()
    if guiActive:
      root = WidgetNode()
      let beginStart = getMonoTime().ticks
      ui.beginWidgets(guiViewport(), guiViewport(), uiInput)
      if guiDiagnostics.enabled():
        guiDiagnostics.afterBeginTicks = getMonoTime().ticks
        guiDiagnostics.stageBeginNs = guiDiagnostics.afterBeginTicks - beginStart

  proc draw*(ui: var WidgetUi, root: WidgetNode, artist: Artist2D) {.order: 100.} =
    let popups = ui.messages.len > 0 or ui.toasts.len > 0
    if popups:
      discard ui.gui.build:
        PopupLayer(ui)
    let bg = ui.theme.background
    let paintStart = getMonoTime().ticks
    if guiDiagnostics.enabled(): guiDiagnostics.stageBuildNs = paintStart - guiDiagnostics.afterBeginTicks
    let background = if bg.a >= 1: some(bg) else: none(chroma.Color)
    if guiDirectWindow:
      discard ui.gui.renderWindow(artist, root, background)
    else:
      discard ui.gui.renderDamage(artist, guiCanvas, root, background)
    if guiDiagnostics.enabled(): guiDiagnostics.stagePaintNs = getMonoTime().ticks - paintStart
    discard ui.gui.takePresent()
    if guiDirectWindow:
      ui.drawDebugOverlay(artist, guiViewport())
      printGuiTiming(artist, ui)
    elif guiCanvas != nil:
      presentGuiCanvas(artist, ui)
      printGuiTiming(artist, ui)
    else:
      guiActive = false

applicationStates:
  var ui: WidgetUi = WidgetUi()
  var uiInput: WidgetInput = WidgetInput()
  var root: WidgetNode = WidgetNode()
  var profiles: GameProfileManager
  var appData: ApplicationDataManager
  var config: ApplicationConfig

template startApplication*(applicationConfig: ApplicationConfig) =
  generatePluginContext()
  loadDynamicPlugins()
  try:
    var app {.inject.} = createApplication(applicationConfig)
    var artist {.inject.} = app.sdlApplication.artist
    app.start()
    generateApplicationStates()
    config = applicationConfig
    dispatchPluginHook("load")
    while not app.stopped:
      if guiDiagnostics.enabled(): guiDiagnostics.stampIterStart = getMonoTime().ticks
      dispatchPluginHook("update")
      if guiDiagnostics.enabled(): guiDiagnostics.stampAfterUpdate = getMonoTime().ticks
      if guiActive and not app.stopped:
        beginDraw(app)
        if guiDiagnostics.enabled(): guiDiagnostics.stampAfterBeginDraw = getMonoTime().ticks
        dispatchPluginHook("draw")
        if guiDiagnostics.enabled():
          guiDiagnostics.stampAfterDraw = getMonoTime().ticks
          guiDiagnostics.hookDrawNs = guiDiagnostics.stampAfterDraw - guiDiagnostics.stampAfterBeginDraw
        if guiActive:
          if endDraw(app):
            guiLastPresentTicks = getMonoTime().ticks
            guiLastPresentWinW = guiWindowSize.x
            guiLastPresentWinH = guiWindowSize.y
            if guiPresentBlocked:
              guiDiagnostics.lastBlockedCount = guiDiagnostics.blockedCount
              guiDiagnostics.lastBlockedMs = (guiLastPresentTicks -
                guiDiagnostics.blockedStartTicks) div 1_000_000
              guiDiagnostics.blockedCount = 0
            guiPresentBlocked = false
            inc guiDiagnostics.framesSincePrint
          else:
            if guiDiagnostics.blockedCount == 0:
              guiDiagnostics.blockedStartTicks = getMonoTime().ticks
            inc guiDiagnostics.blockedCount
            inc guiDiagnostics.skippedSincePrint
            guiPresentBlocked = true
          if guiDiagnostics.enabled():
            guiDiagnostics.endDrawNs = getMonoTime().ticks - guiDiagnostics.stampAfterDraw
            guiDiagnostics.iterNs = getMonoTime().ticks - guiDiagnostics.stampIterStart
        else: app.artist2D.cancelFrame()
      guiDiagnostics.traceIteration(artist, guiActive, guiPresentBlocked,
        guiWindowSize, vec2(guiLastPresentWinW, guiLastPresentWinH))
    stopEventPump()

  except SDLError as error:
    stderr.writeLine(error.msg)
    quit(QuitFailure)
  except SerializationError as error:
    stderr.writeLine(formatSerializationError(error))
    quit(QuitFailure)
