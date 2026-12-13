import std/[macros, macrocache, math, monotimes, options, os, strutils, times]
import sdl3
import plugnim
import nifkit

import ./ui/widgets/context
import ./drawing/artist2d
import ./benchmarking/guiTiming
import ./profiles/gameProfiles
import ./appdata/applicationData
import ./scenes as ellipseScenes
import ./asepriteConform
import ./serialization/files
import ./fileDialogs

export plugnim, artist2d, context, gameProfiles, applicationData, ellipseScenes, nifkit, fileDialogs

type
  SDLApplication* = object
    window: Window
    artist: Artist2D
    videoInitialized: bool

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

const
  reloadRequestFileName* = "reload-request"
  reloadRequestVersion* = 1
  reloadRequestMaxBytes = 4096

proc reloadRequestPath*(applicationId: string): string {.raises: [SerializationError].} =
  applicationDirectory(applicationId) / stateDirectoryName / reloadRequestFileName

proc writeReloadRequest*(applicationId: string) {.raises: [SerializationError].} =
  if applicationId.len == 0:
    raise newSerializationError(seInvalidName, "Reload request applicationId must not be empty")
  if '\n' in applicationId or '\r' in applicationId:
    raise newSerializationError(seInvalidName, "Reload request applicationId must not contain line breaks")
  let path = reloadRequestPath(applicationId)
  ensureDirectory(parentDir(path))
  writeFileAtomic(path, "ellipse-reload-request\nversion=" & $reloadRequestVersion &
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
  version == reloadRequestVersion and storedApplication == applicationId and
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
    if getFileSize(path) > reloadRequestMaxBytes:
      problem = "file is larger than " & $reloadRequestMaxBytes & " bytes"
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

import ./guiPlugin
export guiPlugin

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

plugin Profiles:
  proc load*(profiles: var GameProfileManager, config: ApplicationConfig) {.order: -200.} =
    profiles = GameProfileManager.init(config.applicationId)

plugin AppData:
  proc load*(appData: var ApplicationDataManager, config: ApplicationConfig) {.order: -200.} =
    appData = ApplicationDataManager.init(config.applicationId)

applicationStates:
  var ui: WidgetUi = WidgetUi()
  var uiInput: WidgetInput = WidgetInput()
  var root: WidgetNode = WidgetNode()
  var profiles: GameProfileManager
  var appData: ApplicationDataManager
  var scenes: SceneStack = SceneStack.init()
  var config: ApplicationConfig

template startApplication*(applicationConfig: ApplicationConfig) =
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
      if guiDiagnostics.enabled(): guiDiagnostics.stampIterStart = getMonoTime().ticks
      scenes.resolve()
      dispatchPluginHook("unloadScene")
      discard scenes.handleUnload()
      dispatchPluginHook("loadScene")
      discard scenes.handleLoad()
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
