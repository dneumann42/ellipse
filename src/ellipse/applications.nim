import std/[macros, macrocache, math, monotimes, options, os, strutils, times]
import sdl3
import plugnim
when defined(linux):
  import posix
import nifkit

import ./ui/widgets/[context, popups]
import ./drawing/artist2d
import ./benchmarking/guiTiming
import ./profiles/gameProfiles
import ./appdata/applicationData
import ./scenes as ellipseScenes
import ./asepriteConform
import ./serialization/files
import ./fileDialogs
import ./drops
import ./platform/video
when defined(windows):
  import ./platform/layershellStub
else:
  import ./platform/layershell
import ./ecs
import ./orders

export plugnim, orders, artist2d, context, gameProfiles, applicationData, ellipseScenes, nifkit, fileDialogs, drops, ecs
when defined(windows):
  export layershellStub
else:
  export layershell

type
  SDLApplication* = object
    window: Window
    artist: Artist2D
    videoInitialized: bool
    layerShell: LayerShell
    layerPending: bool
    layerDisplay: ptr WlDisplay
    layerSurface: ptr WlProxy
    layerCfg: LayerConfig
    headless*: bool
    streamPath*: string
    streamLogical*: Vec2
    streamScale*: float32

  ApplicationState* = enum
    Stopped
    Running
    Paused

  ShutdownMode* = enum
    ShutdownNormal
    ShutdownReload

  ApplicationConfig* = object
    applicationId*: string
    title*: string
    size*: Vec2
    layer*: LayerConfig ## wlr-layer-shell dock (bars/panels); plain window fallback if unsupported
    streamSocket*: string ## unix socket path: run headless and stream the UI there ("" = windowed; ELLIPSE_STREAM env also enables)
    ecsSection*: string ## appData section for automatic ECS snapshot save/restore ("" = disabled)
    palette*: seq[chroma.Color] ## enforced 2D palette: builtin-shader draws and clears snap to the
                         ## nearest entry (any count); empty = off. See Artist2D.setPalette
    fixedDt*: float32 ## fixed simulation tick seconds; 0 = realtime
                      ## (damage-driven loop, dt = measured frame time)

  Application* = object
    state: ApplicationState
    shutdownMode: ShutdownMode
    sdlApplication: SDLApplication

  IsApplication* = concept t
    t.state is ApplicationState

proc state*(app: Application): ApplicationState = app.state

proc stopped*[T: IsApplication](self: T): bool =
  result = self.state == Stopped
proc stop*[T: IsApplication](self: var T) =
  self.state = Stopped

proc shutdownMode*(app: Application): ShutdownMode = app.shutdownMode

proc reloadRequested*(app: Application): bool =
  app.shutdownMode == ShutdownReload

proc stop*(self: var Application, mode: ShutdownMode) =
  if mode == ShutdownReload:
    self.shutdownMode = ShutdownReload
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
  if sdl.layerShell != nil:
    destroyLayer(sdl.layerShell)
  if sdl.window != nil:
    destroyWindow(sdl.window)
  if sdl.videoInitialized:
    quitSubSystem(INIT_VIDEO)
    sdl3.quit()

proc `=copy`(a: var SDLApplication, b: SDLApplication) {.error.}
proc `=copy`(a: var Application, b: Application) {.error.}

proc artist2D*(app: Application): Artist2D = app.sdlApplication.artist

proc window*(app: Application): Window = app.sdlApplication.window

proc setWindowTitle*(app: Application; title: string): bool =
  if app.sdlApplication.window == nil: return false
  sdl3.setWindowTitle(app.sdlApplication.window, title.cstring)

proc setClipboardText*(text: string): bool =
  sdl3.setClipboardText(text.cstring)

proc getClipboardText*(): string =
  ## "" if none. SDL string is ours to free - freed here
  if not sdl3.hasClipboardText(): return ""
  let raw = sdl3.getClipboardText()
  if raw == nil: return ""
  result = $raw
  sdlFree(raw)

proc hasClipboardText*(): bool = sdl3.hasClipboardText()

proc systemThemeIsLight*(): bool =
  sdl3.getSystemTheme() == SYSTEM_THEME_LIGHT

const
  ReloadRequestFileName* = "reload-request"
  ReloadRequestVersion* = 1
  ReloadRequestMaxBytes = 4096

proc reloadRequestPath*(applicationId: string): string {.raises: [SerializationError].} =
  applicationDirectory(applicationId) / StateDirectoryName / ReloadRequestFileName

proc writeReloadRequest*(applicationId: string) {.raises: [SerializationError].} =
  if applicationId.len == 0:
    raise newSerializationError(SerializationErrorKind.InvalidName, "Reload request applicationId must not be empty")
  if '\n' in applicationId or '\r' in applicationId:
    raise newSerializationError(SerializationErrorKind.InvalidName, "Reload request applicationId must not contain line breaks")
  let path = reloadRequestPath(applicationId)
  ensureDirectory(parentDir(path))
  writeFileAtomic(path, "ellipse-reload-request\nversion=" & $ReloadRequestVersion &
    "\napplication=" & applicationId & "\nmode=reload\n")

proc clearReloadRequest*(applicationId: string): bool {.discardable, raises: [].} =
  try:
    let path = reloadRequestPath(applicationId)
    if fileExists(path):
      removeFile(path)
    result = not fileExists(path)
  except CatchableError:
    result = false

proc parseReloadRequest(contents: string, applicationId: string): bool {.raises: [].} =
  var versionSeen, applicationSeen, modeSeen: bool
  var versionText, storedApplication, storedMode: string
  for line in contents.splitLines():
    if line == "ellipse-reload-request":
      continue
    elif line.startsWith("version="):
      if versionSeen: return false
      versionSeen = true
      versionText = line["version=".len .. ^1]
    elif line.startsWith("application="):
      if applicationSeen: return false
      applicationSeen = true
      storedApplication = line["application=".len .. ^1]
    elif line.startsWith("mode="):
      if modeSeen: return false
      modeSeen = true
      storedMode = line["mode=".len .. ^1]
    elif line.len > 0:
      return false
  if not (versionSeen and applicationSeen and modeSeen):
    return false
  var version: int
  try:
    version = parseInt(versionText)
  except ValueError:
    return false
  version == ReloadRequestVersion and storedApplication == applicationId and
    storedMode == "reload"

proc noteReloadProblem(message: string) {.raises: [].} =
  try:
    stderr.writeLine(message)
  except CatchableError:
    discard

proc readReloadRequest*(applicationId: string): bool {.raises: [].} =
  var path: string
  try:
    path = reloadRequestPath(applicationId)
  except CatchableError as error:
    noteReloadProblem("ellipse: ignoring reload request for '" & applicationId &
      "': " & error.msg)
    return false
  if not fileExists(path):
    return false
  var valid = false
  var problem = ""
  try:
    if getFileSize(path) > ReloadRequestMaxBytes:
      problem = "file is larger than " & $ReloadRequestMaxBytes & " bytes"
    else:
      let contents = readFile(path)
      if parseReloadRequest(contents, applicationId):
        valid = true
      else:
        problem = "file is corrupt, foreign, or has an unsupported version"
  except CatchableError as error:
    problem = error.msg
  if valid:
    return true
  noteReloadProblem("ellipse: ignoring invalid reload request at '" & path & "'" &
    (if problem.len > 0: ": " & problem else: ""))
  discard clearReloadRequest(applicationId)
  false

proc tryLayerWindow(app: var Application; config: ApplicationConfig): bool =
  ## false = no layer role (windowless); caller falls back to plain window
  when defined(linux):
    if $getCurrentVideoDriver() != "wayland": return false
    let displayPtr = getPointerProperty(getGlobalProperties(),
      PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, nil)
    if displayPtr == nil: return false
    let ls = newLayerShell()
    if not layerShellAvailable(ls, cast[ptr WlDisplay](displayPtr)):
      destroyLayer(ls)
      return false
    let props = createProperties()
    if props == 0:
      destroyLayer(ls)
      return false
    var title = config.title
    discard setStringProperty(props, PROP_WINDOW_CREATE_TITLE_STRING, title.cstring)
    discard setBooleanProperty(props,
      PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN, true)
    discard setBooleanProperty(props, PROP_WINDOW_CREATE_TRANSPARENT_BOOLEAN,
      config.layer.transparent)
    discard setNumberProperty(props, PROP_WINDOW_CREATE_WIDTH_NUMBER,
      int64(max(1, cint(config.size.x))))
    discard setNumberProperty(props, PROP_WINDOW_CREATE_HEIGHT_NUMBER,
      int64(max(1, cint(config.size.y))))
    discard setNumberProperty(props, PROP_WINDOW_CREATE_FLAGS_NUMBER,
      int64(WINDOW_RESIZABLE or WINDOW_HIGH_PIXEL_DENSITY))
    let win = createWindowWithProperties(props)
    destroyProperties(props)
    if win == nil:
      destroyLayer(ls)
      return false
    let winProps = getWindowProperties(win)
    let wlSurface = getPointerProperty(winProps,
      PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
    let wlDisplay = getPointerProperty(winProps,
      PROP_WINDOW_WAYLAND_DISPLAY_POINTER, displayPtr)
    if wlSurface == nil:
      destroyLayer(ls)
      destroyWindow(win)
      return false
    app.sdlApplication.window = win
    app.sdlApplication.layerShell = ls
    if config.layer.deferAttach:
      app.sdlApplication.layerPending = true
      app.sdlApplication.layerDisplay = cast[ptr WlDisplay](wlDisplay)
      app.sdlApplication.layerSurface = cast[ptr WlProxy](wlSurface)
      app.sdlApplication.layerCfg = config.layer
      return true
    if not attachLayer(ls,
        cast[ptr WlDisplay](wlDisplay), cast[ptr WlProxy](wlSurface),
        config.layer):
      destroyLayer(ls)
      destroyWindow(win)
      app.sdlApplication.window = nil
      app.sdlApplication.layerShell = nil
      return false
    let layerSize = takeLayerSize(ls)
    if layerSize.width > 0 and layerSize.height > 0:
      discard setWindowSize(win, layerSize.width, layerSize.height)
    true
  else:
    false

var streamMode* = false

var ellipseQuitSignalSeen = false

proc ellipseSignalHandler(sig: cint) {.noconv.} =
  ellipseQuitSignalSeen = true

proc installEllipseSignalHandler() =
  ## SDL's own TERM/INT handling posts a quit event the (possibly
  ## wedged, display-less) event pump may never deliver. Own the
  ## signals outright: set a flag the main loop polls, so TERM/INT/
  ## HUP unwind through plugin unload (supervisors stop servers).
  when defined(linux):
    discard signal(SIGINT, ellipseSignalHandler)
    discard signal(SIGTERM, ellipseSignalHandler)
    discard signal(SIGHUP, ellipseSignalHandler)

proc ellipseSignalQuitRequested*(): bool = ellipseQuitSignalSeen

when defined(linux):
  proc cPrctl(option: cint, arg2: culong): cint {.
    importc: "prctl", header: "<sys/prctl.h>", sideEffect.}

proc installParentDeathSignal() {.raises: [SDLError].} =
  ## Hotload supervisors pass their pid: a stream server is useless
  ## without its host, so ask the kernel to SIGKILL us when the
  ## creating thread dies -- the one death path no cleanup hook can
  ## cover (supervisor SIGKILLed -> orphaned preview servers).
  when defined(linux):
    let raw = getEnv("ELLIPSE_HOTLOAD_PARENT_PID")
    if raw.len == 0:
      return
    var parentPid = 0
    try:
      parentPid = parseInt(raw)
    except ValueError:
      return
    if parentPid <= 0:
      return
    discard cPrctl(1, 9) ## PR_SET_PDEATHSIG, SIGKILL
    if int(getppid()) != parentPid:
      raise SDLError.newException("hotload supervisor already exited")

proc streamSocketPath(config: ApplicationConfig): string =
  if config.streamSocket.len > 0: result = config.streamSocket
  else: result = getEnv("ELLIPSE_STREAM")

proc parseStreamSize(spec: string; fallback: Vec2): tuple[logical: Vec2, scale: float32] =
  result = (fallback, 1'f32)
  if spec.len == 0: return
  var sizePart = spec
  let at = spec.find('@')
  if at >= 0:
    sizePart = spec[0 ..< at]
    try:
      let parsedScale = parseFloat(spec[at + 1 ..^ 1])
      if parsedScale > 0: result.scale = float32(parsedScale)
    except ValueError:
      discard
  let times = sizePart.find('x')
  if times > 0:
    try:
      let w = parseFloat(sizePart[0 ..< times])
      let h = parseFloat(sizePart[times + 1 ..^ 1])
      if w > 0 and h > 0: result.logical = vec2(float32(w), float32(h))
    except ValueError:
      discard

proc headless*(app: Application): bool = app.sdlApplication.headless
proc streamPath*(app: Application): string = app.sdlApplication.streamPath
proc streamLogicalSize*(app: Application): Vec2 = app.sdlApplication.streamLogical
proc streamScale*(app: Application): float32 = app.sdlApplication.streamScale

proc createApplication*(config: ApplicationConfig): Application {.raises: [SDLError, SerializationError].} =
  if config.applicationId.len == 0:
    raise newSerializationError(SerializationErrorKind.InvalidName, "ApplicationConfig.applicationId must not be empty")
  var app: Application
  let streamPath = streamSocketPath(config)
  if not initEllipseVideo(offscreen = streamPath.len > 0):
    raise SDLError.newException("Could not initialize SDL: " & $getError())
  app.sdlApplication.videoInitialized = true
  installEllipseSignalHandler()
  if streamPath.len > 0:
    installParentDeathSignal()
    app.sdlApplication.headless = true
    app.sdlApplication.streamPath = streamPath
    let parsed = parseStreamSize(getEnv("ELLIPSE_STREAM_SIZE"), config.size)
    app.sdlApplication.streamLogical = parsed.logical
    app.sdlApplication.streamScale = parsed.scale
    streamMode = true
    app.sdlApplication.artist = createArtist2D(nil, logicalSize = parsed.logical)
    if config.palette.len > 0:
      app.sdlApplication.artist.setPalette(config.palette)
    result = move(app)
    return
  var layered = false
  if config.layer.enabled:
    layered = tryLayerWindow(app, config)
  if not layered:
    var flags = WINDOW_RESIZABLE or WINDOW_HIGH_PIXEL_DENSITY
    if config.layer.enabled:
      # no layer shell: borderless always-on-top dock shape, reserves no space
      flags = flags or WINDOW_BORDERLESS or WINDOW_ALWAYS_ON_TOP
    app.sdlApplication.window = createWindow(config.title.cstring,
      cint(config.size.x), cint(config.size.y), flags)
  if app.sdlApplication.window == nil: failSDL("Create 2D window")
  if layered:
    app.sdlApplication.artist = createArtist2D(app.sdlApplication.window,
      logicalSize = config.size)
  else:
    app.sdlApplication.artist = createArtist2D(app.sdlApplication.window)
  if config.palette.len > 0:
    app.sdlApplication.artist.setPalette(config.palette)
  result = move(app)

proc requestAppLayerSize*(app: Application; width, height: int32): bool =
  let ls = app.sdlApplication.layerShell
  if ls == nil: return false
  requestLayerSize(ls, width, height)

proc resizeAppLayer*(app: var Application; width, height: int32): bool =
  ## var-Application form of requestAppLayerSize for callers that
  ## hold the app by pointer (plugin widget bodies resizing a
  ## tray-menu/dock surface as its content height changes).
  let ls = app.sdlApplication.layerShell
  if ls == nil: return false
  requestLayerSize(ls, width, height)

proc docked*(app: Application): bool =
  app.sdlApplication.layerShell != nil and
    layerAttached(app.sdlApplication.layerShell)

proc attachPendingLayer*(app: var Application): bool {.discardable.} =
  ## for deferAttach windows: call once session prereq exists (river WM
  ## connect). true if attached/already
  if app.sdlApplication.layerShell == nil: return app.docked()
  if not app.sdlApplication.layerPending: return app.docked()
  let ls = app.sdlApplication.layerShell
  app.sdlApplication.layerPending = false
  if not attachLayer(ls, app.sdlApplication.layerDisplay,
                     app.sdlApplication.layerSurface,
                     app.sdlApplication.layerCfg):
    return false
  let layerSize = takeLayerSize(ls)
  if layerSize.width > 0 and layerSize.height > 0 and
      app.sdlApplication.window != nil:
    discard setWindowSize(app.sdlApplication.window, layerSize.width,
                          layerSize.height)
  true

proc pollLayer*(app: var Application): bool {.discardable.} =
  ## apply compositor-configured resize. true if resized or closed (closed stops app)
  let ls = app.sdlApplication.layerShell
  if ls == nil: return false
  if layerClosed(ls):
    app.stop()
    return true
  let layerSize = takeLayerSize(ls)
  if layerSize.changed and layerSize.width > 0 and layerSize.height > 0 and
      app.sdlApplication.window != nil:
    discard setWindowSize(app.sdlApplication.window, layerSize.width,
                          layerSize.height)
    return true
  false

import ./guiPlugin
export guiPlugin

proc beginDraw*(app: Application) = app.artist2D.beginFrame()

proc endDraw*(app: Application): bool {.discardable.} = app.artist2D.endFrame()

macro dispatchPluginHook(name: static[string]): untyped =
  newCall(bindSym"generatePluginFunctionCalls", ident(name))

const
  GameStates = CacheSeq"GameStates"

macro applicationStates*(blk) =
  # Incremental compilation may execute this macro more than once for the
  # same module (frontend + sem replay); dedupe so the shared CacheSeq
  # does not accumulate duplicate state declarations.
  for b in blk:
    var exists = false
    for a in GameStates:
      if a.treeRepr == b.treeRepr:
        exists = true
        break
    if not exists:
      GameStates.add b

macro generateApplicationStates*() =
  var nodes = nnkStmtList.newTree()
  var seen: seq[string]
  for a in GameStates:
    let r = a.treeRepr
    if r notin seen:
      seen.add r
      nodes.add a
  nodes

plugin Profiles:
  proc load*(profiles: var GameProfileManager, config: ApplicationConfig) {.order: EllipseLoadInit.} =
    profiles = GameProfileManager.init(config.applicationId)

plugin AppData:
  proc load*(appData: var ApplicationDataManager, config: ApplicationConfig) {.order: EllipseLoadInit.} =
    appData = ApplicationDataManager.init(config.applicationId)

# ECS state vars: ecs/catalog/spawner (see applicationStates below).
# Init runs first (order -200, with Profiles/AppData); snapshot
# restore runs at order 200 -- after app plugins' load hooks have
# defined archetypes / touched component types -- and saving happens
# on unload. Both only when config.ecsSection != "".
plugin Ecs:
  proc load*(ecs: var Ecs, catalog: var ArchetypeCatalog,
             spawner: var Spawner) {.order: EllipseLoadInit.} =
    ecs = newEcs()
    catalog = newArchetypeCatalog()
    spawner = catalog.spawner(ecs)

  proc load*(ecs: var Ecs, catalog: var ArchetypeCatalog,
             appData: var ApplicationDataManager,
             config: ApplicationConfig) {.order: EllipseEcsRestore.} =
    if config.ecsSection.len > 0 and appData.hasSection(config.ecsSection):
      catalog.touchAll(ecs)
      discard ecs.loadFromManager(appData, config.ecsSection)

  proc unload*(ecs: Ecs, appData: var ApplicationDataManager,
               config: ApplicationConfig) =
    if config.ecsSection.len > 0:
      ecs.saveToManager(appData, config.ecsSection)

applicationStates:
  var ui: WidgetUi = newWidgetUi()
  var uiInput: WidgetInput = WidgetInput()
  var root: WidgetNode = WidgetNode()
  var profiles: GameProfileManager
  var appData: ApplicationDataManager
  var ecs: Ecs
  var catalog: ArchetypeCatalog
  var spawner: Spawner
  var scenes: SceneStack = SceneStack.init()
  var config: ApplicationConfig

template startApplication*(applicationConfig: ApplicationConfig) =
  mixin ui
  block:
    let ellipseConform = runConformSpritesCommandLine()
    if ellipseConform.handled:
      quit(if ellipseConform.success: 0 else: QuitFailure)
  generatePluginContext()
  loadDynamicPlugins()
  try:
    var app {.inject.} = createApplication(applicationConfig)
    var artist {.inject.} = app.sdlApplication.artist
    app.start()
    generateApplicationStates()
    config = applicationConfig
    var ellipseLastIterNs = getMonoTime().ticks
    var ellipseTickDeadlineNs: int64 = 0
    let ellipseFixedStepNs = if applicationConfig.fixedDt > 0:
                               int64(applicationConfig.fixedDt.float64 * 1_000_000_000.0 + 0.5)
                             else: 0'i64
    var ellipsePendingReload = readReloadRequest(applicationConfig.applicationId)
    var ellipseLoadCompleted = false
    var ellipseUnloadDispatched = false
    var ellipseShutdownFailed = false
    dispatchPluginHook("load")
    ellipseLoadCompleted = true
    if ellipsePendingReload and not app.stopped:
      if clearReloadRequest(applicationConfig.applicationId):
        dispatchPluginHook("reload")
      else:
        stderr.writeLine("ellipse: could not consume reload request; " &
          "skipping reload, state saved by a previous run will be ignored")
    while not app.stopped:
      if ellipseSignalQuitRequested():
        app.stop()
      if ellipseFixedStepNs > 0:
        var tickNowNs = getMonoTime().ticks
        if ellipseTickDeadlineNs == 0:
          ellipseTickDeadlineNs = tickNowNs
        while tickNowNs < ellipseTickDeadlineNs:
          delayNS(uint64(ellipseTickDeadlineNs - tickNowNs))
          tickNowNs = getMonoTime().ticks
        ellipseTickDeadlineNs += ellipseFixedStepNs
        if ellipseTickDeadlineNs < tickNowNs:
          ellipseTickDeadlineNs = tickNowNs + ellipseFixedStepNs
      if guiDiagnostics.enabled(): guiDiagnostics.stampIterStart = getMonoTime().ticks
      scenes.resolve()
      dispatchPluginHook("unloadScene")
      discard scenes.handleUnload()
      dispatchPluginHook("loadScene")
      discard scenes.handleLoad()
      # Per-frame timing inputs, let-bound for this iteration: hooks
      # receive them by value; a var param cannot bind a let, so no
      # plugin can rewrite the timestep for later plugins.
      let iterNowNs = getMonoTime().ticks
      let frameDt {.inject.} = clamp(float32(iterNowNs - ellipseLastIterNs) / 1_000_000_000'f32,
                          0'f32, 0.25'f32)
      ellipseLastIterNs = iterNowNs
      let dt {.inject.} = if ellipseFixedStepNs > 0: applicationConfig.fixedDt
               else: frameDt
      dispatchPluginHook("update")
      let timing = guiDiagnostics.enabled()
      if timing: guiDiagnostics.stageBuildNs = 0
      if guiActive and not app.stopped and ui.gui.widgetFrameOpen():
        let buildStart = if timing: getMonoTime().ticks else: 0'i64
        dispatchPluginHook("buildUi")
        if not app.stopped:
          ui.buildWidgetPopups()
          ui.gui.resolveOnly(root)
        if timing:
          guiDiagnostics.stageBuildNs = getMonoTime().ticks - buildStart
      if timing: guiDiagnostics.stampAfterUpdate = getMonoTime().ticks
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
            ui.recordGuiPresent(artist, guiLastPresentTicks)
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
            ui.retryGuiPresent()
            if guiDiagnostics.blockedCount == 0:
              guiDiagnostics.blockedStartTicks = getMonoTime().ticks
            inc guiDiagnostics.blockedCount
            inc guiDiagnostics.skippedSincePrint
            guiPresentBlocked = true
          if guiDiagnostics.enabled():
            guiDiagnostics.endDrawNs = getMonoTime().ticks - guiDiagnostics.stampAfterDraw
            guiDiagnostics.iterNs = getMonoTime().ticks - guiDiagnostics.stampIterStart
          dispatchPluginHook("afterPresent")
        else:
          app.artist2D.cancelFrame()
          ui.drawGuiOverlayOnly(app, artist)
      elif not app.stopped:
        ui.drawGuiOverlayOnly(app, artist)
      guiDiagnostics.traceIteration(artist, guiActive, guiPresentBlocked,
        guiWindowSize, vec2(guiLastPresentWinW, guiLastPresentWinH))
    let ellipseMode = app.shutdownMode
    if ellipseLoadCompleted and not ellipseUnloadDispatched:
      ellipseUnloadDispatched = true
      try:
        scenes.resolve()
        dispatchPluginHook("unloadScene")
        discard scenes.handleUnload()
        discard scenes.handleLoad()
      except SDLError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: scene teardown failed: " & error.msg)
      except SerializationError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: scene teardown failed: " &
          formatSerializationError(error))
      except CatchableError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: scene teardown failed: " & error.msg)
      try:
        dispatchPluginHook("unload")
      except SDLError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: plugin unload failed: " & error.msg)
      except SerializationError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: plugin unload failed: " &
          formatSerializationError(error))
      except CatchableError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: plugin unload failed: " & error.msg)
    stopEventPump()
    if ellipseMode == ShutdownReload and ellipseLoadCompleted and
        not ellipseShutdownFailed:
      try:
        writeReloadRequest(applicationConfig.applicationId)
      except SerializationError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: could not write reload request: " &
          formatSerializationError(error))
      except CatchableError as error:
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: could not write reload request: " & error.msg)
    else:
      if not clearReloadRequest(applicationConfig.applicationId):
        ellipseShutdownFailed = true
        stderr.writeLine("ellipse: could not clear reload request")
    if ellipseShutdownFailed:
      quit(QuitFailure)

  except SDLError as error:
    stderr.writeLine(error.msg)
    quit(QuitFailure)
  except SerializationError as error:
    stderr.writeLine(formatSerializationError(error))
    quit(QuitFailure)
