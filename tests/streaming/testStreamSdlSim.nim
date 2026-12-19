import std/[options, os, unittest]
import bumpy, chroma, sdl3, vmath
import ellipse/streaming/[client, protocol, remoteView, serverHost, transport]
import ellipse/ui/simSdl
import ellipse/ui/widgets
import ellipse/ui/watched
import std/sets

proc cSetenv(name, value: cstring; overwrite: cint): cint {.
  importc: "setenv", header: "<stdlib.h>".}

const interFont = staticRead("../../assets/fonts/inter/Inter-Regular.ttf")

var pgCount = watched(0)
var pgWord = watched("hi")
var pgStepSize = watched(1.0)
var pgSlider = watched(0.5)

widget PgBody(ui: var WidgetUi) -> WidgetNode:
  watches pgCount, pgWord, pgStepSize, pgSlider
  var minus, plus = false
  let decButton = Button(widgetId("pg/dec"), ui, "Decrease"):
    event Pressed:
      minus = true
  let incButton = Button(widgetId("pg/inc"), ui, "Increase"):
    event Pressed:
      plus = true
  if plus:
    pgCount := pgCount.value + int(pgStepSize.value)
  if minus:
    pgCount := pgCount.value - int(pgStepSize.value)
  let slider = pgSlider.bound(v):
    Slider(widgetId("pg/slider"), ui, "pg/slider", v, 0.0, 1.0, 0.1,
      width = px(200))
  let wordField = pgWord.bound(v):
    TextField(widgetId("pg/word"), ui, v, "type here", width = 240)
  ui.gui.build:
    column([
      Label(ui, $pgCount.value, size = 40, height = 52),
      row([decButton, incButton], gap = 12'px),
      slider,
      wordField
    ], gap = 12'px, padding = 20'px, align = AlignStart)

proc playgroundScene(ui: var WidgetUi): WidgetNode =
  PgBody(ui)

proc setupEnv(): Artist2D =
  if getEnv("SDL_VIDEODRIVER").len == 0:
    discard cSetenv("SDL_VIDEODRIVER", "offscreen", 1)
  doAssert initSubSystem(INIT_VIDEO), $getError()
  result = createArtist2D(nil)

suite "sdl-simulated playground (direct)":
  test "click, fast-click, text, wheel and keys through SDL translation":
    let artist = setupEnv()
    defer:
      artist.close()
      sdl3.quit()
    pgCount := 0
    pgWord := "hi"
    pgStepSize := 1.0
    pgSlider := 0.5
    let sim = newUiSim(playgroundScene, rect(0'f32, 0'f32, 1280, 720))
    sim.ui.theme = darkWidgets()
    sim.ui.font = artist.loadWidgetFontData(interFont)
    let sdl = newSdlSim(sim)
    discard sdl.frame()
    discard sdl.frame()
    let ranClick = sdl.click(widgetId("pg/inc"))
    doAssert pgCount.value == 1, "clickAt inc -> " & $pgCount.value
    doAssert "Label" in ranClick, "count label did not rerun after click: " & $ranClick
    discard sdl.clickFast(widgetId("pg/inc"))
    doAssert pgCount.value == 2, "clickFast inc -> " & $pgCount.value
    discard sdl.click(widgetId("pg/dec"))
    doAssert pgCount.value == 1, "clickAt dec -> " & $pgCount.value
    discard sdl.click(widgetId("pg/word"))
    discard sdl.textInput("!")
    doAssert pgWord.value == "hi!", pgWord.value
    let sliderBounds = sim.bounds(widgetId("pg/slider"))
    discard sdl.wheelAt(sliderBounds.xy + sliderBounds.wh * 0.5'f32, vec2(0, 1))
    doAssert abs(pgSlider.value - 0.6) < 0.001, $pgSlider.value
    discard sdl.wheelAt(sliderBounds.xy + sliderBounds.wh * 0.5'f32, vec2(0, 1))
    doAssert abs(pgSlider.value - 0.7) < 0.001, $pgSlider.value

suite "sdl-simulated dumbclient (nested)":
  test "parent SDL clicks and text reach the child app":
    let artist = setupEnv()
    defer:
      artist.close()
      sdl3.quit()
    pgCount := 0
    pgWord := "hi"
    pgStepSize := 1.0
    pgSlider := 0.5
    let childPath = getTempDir() / "ellipse-stream-sdlsim-child.sock"
    removeSocket(childPath)
    var childUi = WidgetUi()
    childUi.theme = darkWidgets()
    childUi.font = artist.loadWidgetFontData(interFont)
    let childHost = newStreamServerHost(childPath)
    defer: childHost.close()
    let childPresenter = newStreamPresenter(childHost, vec2(1280, 720), 1'f32, "child")
    let childSession = remoteSessionFor(widgetId("remote"), childPath)
    childSession.setArtist(artist)
    var childInput = WidgetInput()
    proc stepChild() =
      let polled = childPresenter.pollFrame(childUi, artist, childInput, 100)
      if polled:
        let tree = childUi.gui.build:
          playgroundScene(childUi)
        childPresenter.presentFrame(childUi, artist, tree)
    let parentSim = newUiSim(proc(ui: var WidgetUi): WidgetNode =
      DumbClient(ui, "remote", childPath, artist = artist),
      rect(0'f32, 0'f32, 1280, 720))
    parentSim.ui.theme = darkWidgets()
    parentSim.ui.font = artist.loadWidgetFontData(interFont)
    let sdl = newSdlSim(parentSim)
    proc stepParent() =
      sleep(20)
      discard sdl.frame()
      childSession.poll(artist)
    proc settleBoth() =
      for _ in 0 ..< 4:
        stepChild()
        stepParent()
        stepChild()
    settleBoth()
    doAssert childSession.hasFrame
    let incBounds = childUi.gui.widgetBounds(widgetId("pg/inc")).get
    let incPoint = incBounds.xy + incBounds.wh * 0.5'f32
    discard sdl.clickAt(incPoint)
    settleBoth()
    doAssert pgCount.value == 1, "nested clickAt inc -> " & $pgCount.value
    let pixelsBefore = childSession.canvasPixels()
    discard sdl.clickFast(incPoint)
    settleBoth()
    doAssert pgCount.value == 2, "nested clickFast inc -> " & $pgCount.value
    doAssert childSession.canvasPixels() != pixelsBefore,
      "count label pixels did not change after nested clickFast"
    let fieldBounds = childUi.gui.widgetBounds(widgetId("pg/word")).get
    let fieldPoint = fieldBounds.xy + vec2(30'f32, fieldBounds.h / 2)
    discard sdl.clickAt(fieldPoint)
    settleBoth()
    discard sdl.textInput("!")
    settleBoth()
    doAssert pgWord.value == "hi!", pgWord.value
