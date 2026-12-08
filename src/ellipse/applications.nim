import std/macros
import sdl3
import plugnim
import ./drawing/artist2d
export plugnim, artist2d

type
  SDLApplication* = object
    window: Window
    artist: Artist2D
    videoInitialized: bool

  ApplicationState* = enum
    Stopped
    Running
    Paused
    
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

proc createApplication*(): Application {.raises: [SDLError].} =
  var app: Application
  if not initSubSystem(INIT_VIDEO):
    raise SDLError.newException("Could not initialize SDL: " & $getError())
  app.sdlApplication.videoInitialized = true
  app.sdlApplication.window = createWindow("Window", 1280, 720,
    WINDOW_RESIZABLE or WINDOW_HIGH_PIXEL_DENSITY)
  if app.sdlApplication.window == nil: failSDL("Create 2D window")
  app.sdlApplication.artist = createArtist2D(app.sdlApplication.window)
  result = move(app)

proc processEvents*(app: var Application) =
  var event: Event
  while pollEvent(event):
    if event.type == EVENT_QUIT:
      app.stop()

proc beginDraw*(app: Application) = app.artist2D.beginFrame()

proc endDraw*(app: Application) = app.artist2D.endFrame()

macro dispatchPluginHook(name: static[string]): untyped =
  newCall(bindSym"generatePluginFunctionCalls", ident(name))

template startApplication*() =
  generatePluginContext()
  loadDynamicPlugins()
  try:
    var app {.inject.} = createApplication()
    app.start()
    dispatchPluginHook("load")
    while not app.stopped:
      app.processEvents()
      dispatchPluginHook("update")

      beginDraw(app)
      dispatchPluginHook("draw")
      endDraw(app)

  except SDLError:
    stderr.writeLine(getCurrentExceptionMsg())
    quit(QuitFailure)
