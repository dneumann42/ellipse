import std/[options, os, unittest]
import bumpy, chroma, sdl3, vmath
import ellipse/streaming/[client, protocol, remoteView, serverHost, transport]
import ellipse/ui/widgets
import ellipse/ui/watched
import std/sets

var pgCount = watched(0)
var pgWord = watched("hotload me")
var pgHeadlineSize = watched(84.0)
var pgStepSize = watched(1.0)

widget PgLoopBody(ui: var WidgetUi) -> WidgetNode:
  watches pgCount, pgWord, pgHeadlineSize, pgStepSize
  var minus, plus, reset = false
  let decButton = Button(widgetId("pg/dec"), ui, "Decrease"):
    event Pressed:
      minus = true
  let incButton = Button(widgetId("pg/inc"), ui, "Increase"):
    event Pressed:
      plus = true
  let resetButton = Button(widgetId("pg/reset"), ui, "Reset"):
    event Pressed:
      reset = true
  if plus:
    pgCount := pgCount.value + int(pgStepSize.value)
  if minus:
    pgCount := pgCount.value - int(pgStepSize.value)
  if reset:
    pgCount := 0
  let stepSlider = pgStepSize.bound(v):
    Slider(widgetId("pg/step"), ui, "pg/step", v, 1.0, 10.0, 1.0, width = 280'px)
  let wordField = pgWord.bound(v):
    TextField(widgetId("pg/word"), ui, v, "Type something", width = 360)
  ui.gui.build:
    column([
      Label(ui, "ELLIPSE PLAYGROUND", size = 13, muted = true, height = 20),
      Label(ui, $pgCount.value, size = pgHeadlineSize.value,
        height = pgHeadlineSize.value + 16),
      row([decButton, incButton, resetButton], gap = 12'px),
      Labeled(ui, "Step", stepSlider),
      wordField
    ], gap = 18'px, padding = 36'px, align = AlignCenter)

const interFont = staticRead("../../assets/fonts/inter/Inter-Regular.ttf")

proc cSetenv(name, value: cstring; overwrite: cint): cint {.
  importc: "setenv", header: "<stdlib.h>".}

var clockNs: int64

type SceneState = object
  pressed: bool
  toggle: bool

proc scene(ui: var WidgetUi; state: var SceneState): WidgetNode =
  let inter = ui.interactionOf(widgetId("swatch"))
  if inter.pressedNow:
    state.pressed = true
  state.toggle = not state.toggle
  let ink = if state.pressed: color(0.1, 0.8, 0.2)
    elif state.toggle: color(0.8, 0.1, 0.1)
    else: color(0.1, 0.1, 0.8)
  result = ui.gui.build:
    box(widgetId("swatch"), width = px(120), height = px(60), id = widgetId("swatch")):
      fill(ink)

proc toBytes(pixels: seq[ColorRGBX]): seq[byte] =
  result = newSeq[byte](pixels.len * 4)
  let src = cast[ptr UncheckedArray[byte]](unsafeAddr pixels[0])
  for i in 0 ..< result.len:
    result[i] = src[i]

suite "stream loopback":
  test "server presenter pixels arrive bit-identical at the client":
    if getEnv("SDL_VIDEODRIVER").len == 0:
      discard cSetenv("SDL_VIDEODRIVER", "offscreen", 1)
    doAssert initSubSystem(INIT_VIDEO), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = WidgetUi()
    ui.gui.runtime.clock.source = proc(): int64 = clockNs
    ui.theme = darkWidgets()
    let path = getTempDir() / "ellipse-stream-loopback.sock"
    removeSocket(path)
    let host = newStreamServerHost(path)
    defer: host.close()
    let presenter = newStreamPresenter(host, vec2(400, 300), 1'f32, "loopback")
    let session = newRemoteSession(path)
    defer: session.close()
    session.sendViewport(vec2(400, 300), 1'f32)
    session.poll(artist)
    var state = SceneState()
    var input = WidgetInput()
    proc step(ui: var WidgetUi; artist: Artist2D; presenter: StreamPresenter;
              input: var WidgetInput; state: var SceneState) =
      clockNs += 16_666_667
      doAssert presenter.pollFrame(ui, artist, input, 200)
      let tree = scene(ui, state)
      presenter.presentFrame(ui, artist, tree)
    proc settle(session: RemoteSession; artist: Artist2D; presenter: StreamPresenter) =
      for _ in 0 ..< 200:
        session.poll(artist)
        if session.hasFrame and session.appliedSeq + 1 >= presenter.frameSeq:
          break
        sleep(2)
    for _ in 0 ..< 3:
      step(ui, artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert session.hasFrame
    doAssert session.canvasW == 400 and session.canvasH == 300
    doAssert session.canvasPixels() == toBytes(artist.readPixels(presenter.canvas))

    session.sendViewport(vec2(320, 240), 2'f32)
    for _ in 0 ..< 3:
      step(ui, artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert session.canvasW == 640 and session.canvasH == 480
    doAssert session.canvasPixels() == toBytes(artist.readPixels(presenter.canvas))

    let press = inputToWire(WidgetInput(
      pointer: vec2(20, 20), pressed: some(vec2(20, 20)),
      pressedButton: pbLeft, held: true))
    session.sendInput(press)
    step(ui, artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert state.pressed
    let greenAt = (20 * session.canvasW + 20) * 4
    let streamed = session.canvasPixels()
    doAssert streamed[greenAt] < 80 and streamed[greenAt + 1] > 150

    for _ in 0 ..< 4:
      step(ui, artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert session.canvasPixels() == toBytes(artist.readPixels(presenter.canvas))

  test "slider hover does not move, wheel moves once, button activates":
    if getEnv("SDL_VIDEODRIVER").len == 0:
      discard cSetenv("SDL_VIDEODRIVER", "offscreen", 1)
    doAssert initSubSystem(INIT_VIDEO), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = WidgetUi()
    ui.gui.runtime.clock.source = proc(): int64 = clockNs
    ui.theme = darkWidgets()
    ui.font = artist.loadWidgetFontData(interFont)
    let path = getTempDir() / "ellipse-stream-loopback2.sock"
    removeSocket(path)
    let host = newStreamServerHost(path)
    defer: host.close()
    let presenter = newStreamPresenter(host, vec2(400, 300), 1'f32, "loopback2")
    let session = newRemoteSession(path)
    defer: session.close()
    session.sendViewport(vec2(400, 300), 1'f32)
    session.poll(artist)
    var sliderValue = 0.5
    var clicks = 0
    var input = WidgetInput()
    proc step2(ui: var WidgetUi; artist: Artist2D; presenter: StreamPresenter;
               input: var WidgetInput; value: var float; clicks: var int) =
      clockNs += 16_666_667
      doAssert presenter.pollFrame(ui, artist, input, 200)
      let tree = ui.gui.build:
        column([
          Slider(widgetId("pg2/slider"), ui, "pg2/slider", value, 0.0, 1.0, 0.1,
            width = px(200)),
          Button(widgetId("pg2/inc"), ui, "Increment")
        ], gap = 8'px, padding = 12'px)
      if ui.activated(widgetId("pg2/inc")):
        inc clicks
      presenter.presentFrame(ui, artist, tree)
    for _ in 0 ..< 3:
      step2(ui, artist, presenter, input, sliderValue, clicks)
    let sliderBounds = ui.gui.widgetBounds(widgetId("pg2/slider")).get
    let buttonBounds = ui.gui.widgetBounds(widgetId("pg2/inc")).get
    let sliderPoint = sliderBounds.xy + sliderBounds.wh * 0.75'f32
    session.sendInput(inputToWire(WidgetInput(pointer: sliderPoint)))
    step2(ui, artist, presenter, input, sliderValue, clicks)
    doAssert abs(sliderValue - 0.5) < 0.001
    session.sendInput(inputToWire(WidgetInput(
      pointer: sliderPoint, wheel: vec2(0, 1))))
    step2(ui, artist, presenter, input, sliderValue, clicks)
    doAssert abs(sliderValue - 0.6) < 0.001
    session.sendInput(inputToWire(WidgetInput(pointer: sliderPoint)))
    step2(ui, artist, presenter, input, sliderValue, clicks)
    doAssert abs(sliderValue - 0.6) < 0.001
    let buttonPoint = buttonBounds.xy + buttonBounds.wh * 0.5'f32
    session.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pressed: some(buttonPoint),
      pressedButton: pbLeft, held: true)))
    step2(ui, artist, presenter, input, sliderValue, clicks)
    doAssert clicks == 1
    session.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pointerReleased: some(buttonPoint),
      releasedButton: pbLeft)))
    step2(ui, artist, presenter, input, sliderValue, clicks)
    doAssert clicks == 1

  test "dumbclient widget forwards clicks and keys to the child app":
    if getEnv("SDL_VIDEODRIVER").len == 0:
      discard cSetenv("SDL_VIDEODRIVER", "offscreen", 1)
    doAssert initSubSystem(INIT_VIDEO), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    let childPath = getTempDir() / "ellipse-stream-nested-child.sock"
    let parentPath = getTempDir() / "ellipse-stream-nested-parent.sock"
    removeSocket(childPath)
    removeSocket(parentPath)
    var childUi = WidgetUi()
    childUi.gui.runtime.clock.source = proc(): int64 = clockNs
    childUi.theme = darkWidgets()
    childUi.font = artist.loadWidgetFontData(interFont)
    var parentUi = WidgetUi()
    parentUi.gui.runtime.clock.source = proc(): int64 = clockNs
    parentUi.theme = darkWidgets()
    parentUi.font = artist.loadWidgetFontData(interFont)
    let childHost = newStreamServerHost(childPath)
    defer: childHost.close()
    let childPresenter = newStreamPresenter(childHost, vec2(400, 300), 1'f32, "child")
    let parentHost = newStreamServerHost(parentPath)
    defer: parentHost.close()
    let parentPresenter = newStreamPresenter(parentHost, vec2(400, 300), 1'f32, "parent")
    let childSession = remoteSessionFor(widgetId("remote"), childPath)
    childSession.setArtist(artist)
    let parentClient = newRemoteSession(parentPath)
    defer: parentClient.close()
    parentClient.sendViewport(vec2(400, 300), 1'f32)
    parentClient.poll(artist)
    var clicks = 0
    var fieldText = "hi"
    var childInput = WidgetInput()
    var parentInput = WidgetInput()
    proc stepChild(ui: var WidgetUi; artist: Artist2D; presenter: StreamPresenter;
                   input: var WidgetInput; clicks: var int; fieldText: var string) =
      sleep(20)
      clockNs += 16_666_667
      doAssert presenter.pollFrame(ui, artist, input, 100)
      let tree = ui.gui.build:
        column([
          Button(widgetId("n/inc"), ui, "Increment"),
          TextField(widgetId("n/field"), ui, fieldText, "type here", width = 200)
        ], gap = 8'px, padding = 12'px)
      if ui.activated(widgetId("n/inc")):
        inc clicks
      presenter.presentFrame(ui, artist, tree)
    proc stepParent(ui: var WidgetUi; artist: Artist2D; presenter: StreamPresenter;
                    input: var WidgetInput; childPath: string;
                    session: RemoteSession) =
      sleep(20)
      clockNs += 16_666_667
      doAssert presenter.pollFrame(ui, artist, input, 100)
      let tree = ui.gui.build:
        DumbClient(ui, "remote", childPath, artist = artist)
      presenter.presentFrame(ui, artist, tree)
      session.poll(artist)
    proc settleAll(childUi: var WidgetUi; parentUi: var WidgetUi; artist: Artist2D;
                   childPresenter, parentPresenter: StreamPresenter;
                   childInput, parentInput: var WidgetInput;
                   clicks: var int; fieldText: var string;
                   childPath: string; session: RemoteSession) =
      for _ in 0 ..< 4:
        stepChild(childUi, artist, childPresenter, childInput, clicks, fieldText)
        stepParent(parentUi, artist, parentPresenter, parentInput, childPath, session)
        stepChild(childUi, artist, childPresenter, childInput, clicks, fieldText)
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    doAssert childSession.hasFrame
    let buttonBounds = childUi.gui.widgetBounds(widgetId("n/inc")).get
    let buttonPoint = buttonBounds.xy + buttonBounds.wh * 0.5'f32
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pressed: some(buttonPoint),
      pressedButton: pbLeft, held: true)))
    stepParent(parentUi, artist, parentPresenter, parentInput, childPath, childSession)
    stepChild(childUi, artist, childPresenter, childInput, clicks, fieldText)
    doAssert clicks == 1
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pointerReleased: some(buttonPoint),
      releasedButton: pbLeft)))
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    doAssert clicks == 1
    let fieldBounds = childUi.gui.widgetBounds(widgetId("n/field")).get
    let fieldPoint = fieldBounds.xy + vec2(30'f32, fieldBounds.h / 2)
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: fieldPoint, pressed: some(fieldPoint),
      pressedButton: pbLeft, held: true)))
    stepParent(parentUi, artist, parentPresenter, parentInput, childPath, childSession)
    stepChild(childUi, artist, childPresenter, childInput, clicks, fieldText)
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: fieldPoint, pointerReleased: some(fieldPoint),
      releasedButton: pbLeft)))
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    parentClient.sendInput(InputMsg(
      pointerX: fieldPoint.x, pointerY: fieldPoint.y,
      keys: @[KeyMsg(kind: uint8(ord(Text)), text: "x")]))
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    doAssert fieldText == "hix", fieldText

  test "playground layout buttons activate":
    if getEnv("SDL_VIDEODRIVER").len == 0:
      discard cSetenv("SDL_VIDEODRIVER", "offscreen", 1)
    doAssert initSubSystem(INIT_VIDEO), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = WidgetUi()
    ui.gui.runtime.clock.source = proc(): int64 = clockNs
    ui.theme = darkWidgets()
    ui.font = artist.loadWidgetFontData(interFont)
    let path = getTempDir() / "ellipse-stream-playground.sock"
    removeSocket(path)
    let host = newStreamServerHost(path)
    defer: host.close()
    let presenter = newStreamPresenter(host, vec2(1280, 720), 1'f32, "pg")
    let session = newRemoteSession(path)
    defer: session.close()
    session.sendViewport(vec2(1280, 720), 1'f32)
    session.poll(artist)
    pgCount := 0
    pgWord := "hotload me"
    pgHeadlineSize := 84.0
    pgStepSize := 1.0
    var input = WidgetInput()
    proc stepPg(ui: var WidgetUi; artist: Artist2D; presenter: StreamPresenter;
                input: var WidgetInput) =
      clockNs += 16_666_667
      doAssert presenter.pollFrame(ui, artist, input, 200)
      let tree = ui.gui.build:
        PgLoopBody(ui)
      presenter.presentFrame(ui, artist, tree)
    for _ in 0 ..< 3:
      stepPg(ui, artist, presenter, input)
    let pixelsBefore = toBytes(artist.readPixels(presenter.canvas))
    let incBounds = ui.gui.widgetBounds(widgetId("pg/inc")).get
    let incPoint = incBounds.xy + incBounds.wh * 0.5'f32
    session.sendInput(inputToWire(WidgetInput(
      pointer: incPoint, pressed: some(incPoint),
      pressedButton: pbLeft, held: true)))
    stepPg(ui, artist, presenter, input)
    doAssert pgCount.value == 1, $pgCount.value
    session.sendInput(inputToWire(WidgetInput(
      pointer: incPoint, pointerReleased: some(incPoint),
      releasedButton: pbLeft)))
    stepPg(ui, artist, presenter, input)
    doAssert pgCount.value == 1, $pgCount.value
    for _ in 0 ..< 200:
      session.poll(artist)
      if session.hasFrame and session.appliedSeq + 1 >= presenter.frameSeq:
        break
      sleep(2)
    doAssert session.canvasPixels() == toBytes(artist.readPixels(presenter.canvas))
    block:
      let streamedAfter = session.canvasPixels()
      var labelChanged = false
      for y in 90 ..< 170:
        for x in 590 ..< 690:
          if streamedAfter[(y * 1280 + x) * 4] != pixelsBefore[(y * 1280 + x) * 4] or
              streamedAfter[(y * 1280 + x) * 4 + 1] != pixelsBefore[(y * 1280 + x) * 4 + 1]:
            labelChanged = true
      doAssert labelChanged, "count label did not repaint after increment (stale region)" 
