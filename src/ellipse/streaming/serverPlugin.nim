import std/[monotimes, options, os, times]
import ../applications
import ../ui/widgets/tooltip
import ./serverHost

const
  StreamDefaultFont = staticRead("../../../assets/fonts/inter/Inter-Regular.ttf")
  StreamSymbolFont = staticRead("../../../assets/fonts/dejavu/DejaVuSans-Symbols.ttf")
  StreamIconFont = staticRead("../../../assets/fonts/lucide/lucide.ttf")

proc clearStreamEdges(input: var WidgetInput) =
  input.pressed = none(Vec2)
  input.pointerReleased = none(Vec2)
  input.pressedButton = pbNone
  input.releasedButton = pbNone
  input.wheel = vec2(0, 0)
  input.keys.setLen(0)
  input.released.setLen(0)

var streamPresenter: StreamPresenter
var streamLastScene: EllipseScene = InvalidScene

plugin StreamHost:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: -100.} =
    if not app.headless: return
    let host = newStreamServerHost(app.streamPath)
    streamPresenter = newStreamPresenter(host, app.streamLogicalSize, app.streamScale)
    if ui.font == nil:
      ui.font = artist.loadWidgetFontData(StreamDefaultFont,
        fallbacks = [StreamSymbolFont], icons = [StreamIconFont])
    if ui.theme == WidgetTheme():
      ui.theme = darkWidgets()
    if ui.tipDelay == initDuration(milliseconds = 0):
      ui.tipDelay = defaultTipDelay
    if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
      ui.gui.debug = true

  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D, root: var WidgetNode, scenes: SceneStack) {.order: -100.} =
    if not app.headless or streamPresenter == nil: return
    let presenter = streamPresenter
    let currentScene = scenes.currentScene()
    if currentScene != streamLastScene:
      streamLastScene = currentScene
      ui.gui.damageAll()
      ui.gui.invalidateAll()
      ui.gui.requestFrame()
    clearStreamEdges(uiInput)
    var waitMs = 1000
    if ui.gui.frameWanted():
      waitMs = 0
    else:
      let wake = ui.gui.nextWake()
      if wake.isSome:
        let remaining = int((wake.get - getMonoTime().ticks) div 1_000_000)
        waitMs = min(waitMs, max(0, remaining))
    discard presenter.host.waitForWork(waitMs)
    var changed = presenter.drainMessages(artist, ui, uiInput)
    presenter.sendPending(artist)
    if presenter.host.quitRequested():
      app.stop()
      changed = true
    presenter.ensureCanvas(artist, ui)
    ui.routeInput(uiInput)
    guiActive = changed or ui.gui.frameWanted()
    if guiActive and not app.stopped:
      root = WidgetNode()
      ui.beginWidgets(presenter.viewportRect, presenter.viewportRect, uiInput)

  proc draw*(ui: var WidgetUi, root: WidgetNode, artist: Artist2D) {.order: 100.} =
    if streamPresenter == nil: return
    streamPresenter.render(ui, root, artist)
