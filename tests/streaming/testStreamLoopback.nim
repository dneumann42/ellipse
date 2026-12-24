import std/[options, os, unittest]
import bumpy, chroma, sdl3, vmath
import ellipse/streaming/[client, protocol, remoteView, serverHost, transport]
import ellipse/ui/widgets
import ellipse/ui/watched
import std/sets
import ellipse/platform/video

var pgCount = watched(0)
var pgWord = watched("hotload me")
var pgHeadlineSize = watched(84.0)
var pgStepSize = watched(1.0)

widget PgLoopBody() -> WidgetNode {.Region.}:
  watches pgCount, pgWord, pgHeadlineSize, pgStepSize
  var minus, plus, reset = false
  let decButton = Button(widgetId("pg/dec"), "Decrease"):
    event Pressed:
      minus = true
  let incButton = Button(widgetId("pg/inc"), "Increase"):
    event Pressed:
      plus = true
  let resetButton = Button(widgetId("pg/reset"), "Reset"):
    event Pressed:
      reset = true
  if plus:
    pgCount := pgCount.value + int(pgStepSize.value)
  if minus:
    pgCount := pgCount.value - int(pgStepSize.value)
  if reset:
    pgCount := 0
  let stepSlider = pgStepSize.bound(v):
    Slider(widgetId("pg/step"), "pg/step", v, 1.0, 10.0, 1.0, width = 280'px)
  let wordField = pgWord.bound(v):
    TextField(widgetId("pg/word"), v, "Type something", width = 360)
  column([
    Label( "ELLIPSE PLAYGROUND", size = 13, muted = true, height = 20),
    Label( $pgCount.value, size = pgHeadlineSize.value,
      height = pgHeadlineSize.value + 16),
    row([decButton, incButton, resetButton], gap = 12'px),
    Labeled( "Step", stepSlider),
    wordField
  ], gap = 18'px, padding = 36'px, align = AlignCenter)

const InterFont = staticRead("../../assets/fonts/inter/Inter-Regular.ttf")

var clockNs: int64

type SceneState = object
  pressed: bool
  toggle: bool

proc scene(ui: var WidgetUi; state: var SceneState): WidgetNode =
  let inter = interactionOf(widgetId("swatch"))
  if inter.pressedNow:
    state.pressed = true
  state.toggle = not state.toggle
  let ink = if state.pressed: color(0.1, 0.8, 0.2)
    elif state.toggle: color(0.8, 0.1, 0.1)
    else: color(0.1, 0.1, 0.8)
  result = currentUi().gui.build:
    box(widgetId("swatch"), width = px(120), height = px(60), id = widgetId("swatch")):
      fill(ink)

proc visiblePixels(artist: Artist2D; presenter: StreamPresenter): seq[byte] =
  artist.readPixelsRects(presenter.canvas,
    [rect(0, 0, float32(presenter.canvasW), float32(presenter.canvasH))])

suite "stream loopback":
  test "server presenter pixels arrive bit-identical at the client":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = newWidgetUi()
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
      doAssert presenter.pollFrame(ui,  artist, input, 200)
      let tree = scene(ui, state)
      presenter.presentFrame(ui,  artist, tree)
    proc settle(session: RemoteSession; artist: Artist2D; presenter: StreamPresenter) =
      for _ in 0 ..< 200:
        session.poll(artist)
        presenter.sendPending(artist)
        if not presenter.wantsSend() and session.hasFrame and session.appliedSeq + 1 >= presenter.frameSeq:
          break
        sleep(2)
    for _ in 0 ..< 3:
      step(ui,  artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert session.hasFrame
    doAssert session.canvasW == 400 and session.canvasH == 300
    doAssert session.canvasPixels() == visiblePixels(artist, presenter)

    session.sendViewport(vec2(320, 240), 2'f32)
    for _ in 0 ..< 3:
      step(ui,  artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert session.canvasW == 640 and session.canvasH == 480
    doAssert session.canvasPixels() == visiblePixels(artist, presenter)

    let press = inputToWire(WidgetInput(
      pointer: vec2(20, 20), pressed: some(vec2(20, 20)),
      pressedButton: PointerButton.Left, held: true))
    session.sendInput(press)
    step(ui,  artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert state.pressed
    let greenAt = (20 * session.canvasW + 20) * 4
    let streamed = session.canvasPixels()
    doAssert streamed[greenAt] < 80 and streamed[greenAt + 1] > 150

    for _ in 0 ..< 4:
      step(ui,  artist, presenter, input, state)
    settle(session, artist, presenter)
    doAssert session.canvasPixels() == visiblePixels(artist, presenter)

  test "slider hover does not move, wheel moves once, button activates":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = newWidgetUi()
    ui.gui.runtime.clock.source = proc(): int64 = clockNs
    ui.theme = darkWidgets()
    ui.font = artist.loadWidgetFontData(InterFont)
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
      doAssert presenter.pollFrame(ui,  artist, input, 200)
      let tree = currentUi().gui.build:
        column([
          Slider(widgetId("pg2/slider"), "pg2/slider", value, 0.0, 1.0, 0.1,
            width = px(200)),
          Button(widgetId("pg2/inc"), "Increment")
        ], gap = 8'px, padding = 12'px)
      if activated(widgetId("pg2/inc")):
        inc clicks
      presenter.presentFrame(ui,  artist, tree)
    for _ in 0 ..< 3:
      step2(ui,  artist, presenter, input, sliderValue, clicks)
    let sliderBounds = widgetBounds(widgetId("pg2/slider")).get
    let buttonBounds = widgetBounds(widgetId("pg2/inc")).get
    let sliderPoint = sliderBounds.xy + sliderBounds.wh * 0.75'f32
    session.sendInput(inputToWire(WidgetInput(pointer: sliderPoint)))
    step2(ui,  artist, presenter, input, sliderValue, clicks)
    doAssert abs(sliderValue - 0.5) < 0.001
    session.sendInput(inputToWire(WidgetInput(
      pointer: sliderPoint, wheel: vec2(0, 1))))
    step2(ui,  artist, presenter, input, sliderValue, clicks)
    doAssert abs(sliderValue - 0.6) < 0.001
    session.sendInput(inputToWire(WidgetInput(pointer: sliderPoint)))
    step2(ui,  artist, presenter, input, sliderValue, clicks)
    doAssert abs(sliderValue - 0.6) < 0.001
    let buttonPoint = buttonBounds.xy + buttonBounds.wh * 0.5'f32
    session.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pressed: some(buttonPoint),
      pressedButton: PointerButton.Left, held: true)))
    step2(ui,  artist, presenter, input, sliderValue, clicks)
    doAssert clicks == 1
    session.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pointerReleased: some(buttonPoint),
      releasedButton: PointerButton.Left)))
    step2(ui,  artist, presenter, input, sliderValue, clicks)
    doAssert clicks == 1

  test "dumbclient widget forwards clicks and keys to the child app":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    let childPath = getTempDir() / "ellipse-stream-nested-child.sock"
    let parentPath = getTempDir() / "ellipse-stream-nested-parent.sock"
    removeSocket(childPath)
    removeSocket(parentPath)
    var childUi = newWidgetUi()
    childUi.gui.runtime.clock.source = proc(): int64 = clockNs
    childUi.theme = darkWidgets()
    childUi.font = artist.loadWidgetFontData(InterFont)
    var parentUi = newWidgetUi()
    parentUi.gui.runtime.clock.source = proc(): int64 = clockNs
    parentUi.theme = darkWidgets()
    parentUi.font = artist.loadWidgetFontData(InterFont)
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
      doAssert presenter.pollFrame(ui,  artist, input, 100)
      let tree = currentUi().gui.build:
        column([
          Button(widgetId("n/inc"), "Increment"),
          TextField(widgetId("n/field"), fieldText, "type here", width = 200)
        ], gap = 8'px, padding = 12'px)
      if activated(widgetId("n/inc")):
        inc clicks
      presenter.presentFrame(ui,  artist, tree)
    proc stepParent(ui: var WidgetUi; artist: Artist2D; presenter: StreamPresenter;
                    input: var WidgetInput; childPath: string;
                    session: RemoteSession) =
      sleep(20)
      clockNs += 16_666_667
      doAssert presenter.pollFrame(ui,  artist, input, 100)
      let tree = currentUi().gui.build:
        DumbClient(currentUi(),  "remote", childPath, artist = artist)
      presenter.presentFrame(ui,  artist, tree)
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
      pressedButton: PointerButton.Left, held: true)))
    stepParent(parentUi, artist, parentPresenter, parentInput, childPath, childSession)
    stepChild(childUi, artist, childPresenter, childInput, clicks, fieldText)
    doAssert clicks == 1
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: buttonPoint, pointerReleased: some(buttonPoint),
      releasedButton: PointerButton.Left)))
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    doAssert clicks == 1
    let fieldBounds = childUi.gui.widgetBounds(widgetId("n/field")).get
    let fieldPoint = fieldBounds.xy + vec2(30'f32, fieldBounds.h / 2)
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: fieldPoint, pressed: some(fieldPoint),
      pressedButton: PointerButton.Left, held: true)))
    stepParent(parentUi, artist, parentPresenter, parentInput, childPath, childSession)
    stepChild(childUi, artist, childPresenter, childInput, clicks, fieldText)
    parentClient.sendInput(inputToWire(WidgetInput(
      pointer: fieldPoint, pointerReleased: some(fieldPoint),
      releasedButton: PointerButton.Left)))
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    parentClient.sendInput(InputMsg(
      pointerX: fieldPoint.x, pointerY: fieldPoint.y,
      keys: @[KeyMsg(Text(text: "x"))]))
    settleAll(childUi, parentUi, artist, childPresenter, parentPresenter,
      childInput, parentInput, clicks, fieldText, childPath, childSession)
    doAssert fieldText == "hix", fieldText

  test "playground layout buttons activate":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = newWidgetUi()
    ui.gui.runtime.clock.source = proc(): int64 = clockNs
    ui.theme = darkWidgets()
    ui.font = artist.loadWidgetFontData(InterFont)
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
      doAssert presenter.pollFrame(ui,  artist, input, 200)
      let tree = currentUi().gui.build:
        PgLoopBody()
      presenter.presentFrame(ui,  artist, tree)
    for _ in 0 ..< 3:
      stepPg(ui,  artist, presenter, input)
    let pixelsBefore = visiblePixels(artist, presenter)
    let incBounds = widgetBounds(widgetId("pg/inc")).get
    let incPoint = incBounds.xy + incBounds.wh * 0.5'f32
    session.sendInput(inputToWire(WidgetInput(
      pointer: incPoint, pressed: some(incPoint),
      pressedButton: PointerButton.Left, held: true)))
    stepPg(ui,  artist, presenter, input)
    doAssert pgCount.value == 1, $pgCount.value
    session.sendInput(inputToWire(WidgetInput(
      pointer: incPoint, pointerReleased: some(incPoint),
      releasedButton: PointerButton.Left)))
    stepPg(ui,  artist, presenter, input)
    doAssert pgCount.value == 1, $pgCount.value
    for _ in 0 ..< 200:
      session.poll(artist)
      presenter.sendPending(artist)
      if not presenter.wantsSend() and session.hasFrame and
          session.appliedSeq + 1 >= presenter.frameSeq:
        break
      sleep(2)
    doAssert session.canvasPixels() == visiblePixels(artist, presenter)
    block:
      let streamedAfter = session.canvasPixels()
      var labelChanged = false
      for y in 90 ..< 170:
        for x in 590 ..< 690:
          if streamedAfter[(y * 1280 + x) * 4] != pixelsBefore[(y * 1280 + x) * 4] or
              streamedAfter[(y * 1280 + x) * 4 + 1] != pixelsBefore[(y * 1280 + x) * 4 + 1]:
            labelChanged = true
      doAssert labelChanged, "count label did not repaint after increment (stale region)"

  test "obsolete and interrupted resize transactions preserve the display":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    let path = getTempDir() / "ellipse-stream-resize.sock"
    let listener = bindServer(path)
    defer:
      closeFd(listener)
      removeSocket(path)
    let session = newRemoteSession(path)
    defer: session.close()
    var fd = acceptClient(listener, 2000)
    defer: closeFd(fd)
    session.sendViewport(vec2(4, 3), 1)
    proc configure(fd: cint; seq, revision, w, h: uint32; full: bool;
                   baseline = 0'u32) =
      let cfg = ConfigureMsg(logicalW: float32(w), logicalH: float32(h), pixelScale: 1,
        canvasW: w, canvasH: h, full: full, revision: revision, baseline: baseline)
      doAssert sendAllBlocking(fd, encodeMessage(MessageKind.Configure, seq, encodeConfigure(cfg)))
    proc finish(fd: cint; seq: uint32) =
      doAssert sendAllBlocking(fd, encodeMessage(MessageKind.FrameEnd, seq, []))
    configure(fd, 0, 1, 4, 3, true)
    let pixels = newSeq[byte](4 * 3 * 4)
    doAssert sendAllBlocking(fd,
      encodeFrameMessage(0, [DeviceRect(w: 4, h: 3)], pixels))
    finish(fd, 0)
    session.poll(artist)
    doAssert session.hasFrame and session.displayExtent() == vec2(4, 3)
    let original = session.mirrorTexture()

    session.sendViewport(vec2(2, 2), 1)
    configure(fd, 1, 2, 2, 2, false, 0)
    session.poll(artist)
    doAssert session.hasPendingConfigure
    doAssert session.canvasPixels() == pixels
    session.sendViewport(vec2(3, 2), 1)
    finish(fd, 1)
    session.poll(artist)
    doAssert session.appliedSeq == 1 and session.displayExtent() == vec2(4, 3)
    configure(fd, 2, 3, 3, 2, false, 1)
    let strip = [255'u8, 0, 0, 255, 255, 0, 0, 255]
    doAssert sendAllBlocking(fd,
      encodeFrameMessage(2, [DeviceRect(x: 2, w: 1, h: 2)], strip))
    session.poll(artist)
    doAssert session.displayExtent() == vec2(4, 3)
    finish(fd, 2)
    session.poll(artist)
    doAssert session.displayExtent() == vec2(3, 2)
    doAssert session.mirrorTexture() == original
    doAssert session.canvasPixels()[8 .. 11] == @strip[0 .. 3]

    let beforeReload = session.canvasPixels()
    session.sendViewport(vec2(2, 2), 1)
    configure(fd, 3, 4, 2, 2, true)
    shutdownFd(fd)
    closeFd(fd)
    fd = -1
    session.poll(artist)
    doAssert session.Closed and session.canvasPixels() == beforeReload
    doAssert session.tryReconnect()
    fd = acceptClient(listener, 2000)
    configure(fd, 0, 1, 2, 2, true)
    let Replacement = newSeq[byte](2 * 2 * 4)
    doAssert sendAllBlocking(fd,
      encodeFrameMessage(0, [DeviceRect(w: 2, h: 2)], Replacement))
    finish(fd, 0)
    session.poll(artist)
    doAssert session.displayExtent() == vec2(2, 2)
    doAssert session.canvasPixels() == Replacement

  test "unacknowledged frames stay bounded while a resize burst converges":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    var ui = newWidgetUi()
    ui.theme = darkWidgets()
    let path = getTempDir() / "ellipse-stream-backpressure.sock"
    let host = newStreamServerHost(path)
    defer: host.close()
    let presenter = newStreamPresenter(host, vec2(96, 64), 1, "backpressure")
    let session = newRemoteSession(path)
    defer: session.close()
    var input: WidgetInput
    proc step() =
      doAssert presenter.pollFrame(ui, artist, input, 2)
      let ink = if int(presenter.logicalW) mod 2 == 0: color(0.1, 0.2, 0.8)
                else: color(0.8, 0.2, 0.1)
      let tree = ui.build:
        box(widgetId("backpressure/swatch"), width = px(100), height = px(40)):
          fill(ink)
      presenter.presentFrame(ui, artist, tree)

    for i in 0 ..< 32:
      session.sendViewport(vec2(float32(96 + i),
        if i mod 2 == 0: 64'f32 else: 80'f32), 1)
      step()
      doAssert host.unacknowledgedFrames() <= 2
    let finalSize = vec2(192, 120)
    session.sendViewport(finalSize, 1)
    for _ in 0 ..< 4: step()
    doAssert host.unacknowledgedFrames() in 1 .. 2
    doAssert not session.hasFrame

    for _ in 0 ..< 300:
      session.poll(artist)
      step()
      if presenter.viewportRect().wh == finalSize: break
      sleep(2)
    doAssert presenter.viewportRect().wh == finalSize
    let expected = visiblePixels(artist, presenter)
    for _ in 0 ..< 300:
      session.poll(artist)
      presenter.sendPending(artist)
      if session.viewportMatches(finalSize, 1) and session.canvasPixels() == expected:
        break
      sleep(2)
    doAssert session.viewportMatches(finalSize, 1)
    doAssert session.canvasPixels() == expected

  test "remote pixel drawing crops and leaves the backdrop at fractional positions":
    doAssert initEllipseVideo(offscreen = true), $getError()
    defer: sdl3.quit()
    let artist = createArtist2D(nil)
    defer: artist.close()
    let backing = artist.createCanvas(8, 2)
    let image = artist.createTexture(4, 1,
      [255'u8, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255],
      Nearest)
    artist.beginCanvasFrame(backing, color(0, 0, 0), vec2(4, 1), vec2(0, 0))
    artist.drawPixelTexture(image, vec2(4, 1), rect(0.6, 0, 3, 0.5))
    artist.drawPixelTexture(image, vec2(4, 1), rect(1, 0.5, 1, 0.5))
    doAssert artist.endFrame()
    let px = artist.readPixels(backing)
    doAssert px[0].r == 0 and px[1].r == 255 and px[2].g == 255
    doAssert px[3].b == 255 and px[4].r == 255 and px[4].g == 255
    doAssert px[5].r == 0 and px[5].g == 0 and px[5].b == 0
    doAssert px[10].r == 255 and px[11].g == 255 and px[12].b == 0

  test "a supervised client rejects an old greeting and connects to its Replacement":
    let path = getTempDir() / "ellipse-stream-greeting.sock"
    let listener = bindServer(path)
    defer:
      closeFd(listener)
      removeSocket(path)
    let session = newRemoteSession(path, waitForHello = true)
    defer: session.close()
    var fd = acceptClient(listener, 2000)
    defer: closeFd(fd)
    setNonBlocking(fd)
    session.sendViewport(vec2(320, 240), 1)
    var received: seq[byte]
    doAssert tryRecv(fd, received) == RecvResult.Eagain
    var oldHello = encodeMessage(MessageKind.Hello, 0, encodeHello("old preview"))
    oldHello[4] = 3
    doAssert sendAllBlocking(fd, oldHello)
    session.poll(nil)
    doAssert session.Closed and session.incompatible
    doAssert not session.tryReconnect()
    closeFd(fd)
    fd = -1

    doAssert session.tryReconnect(replacedPeer = true)
    fd = acceptClient(listener, 2000)
    setNonBlocking(fd)
    doAssert tryRecv(fd, received) == RecvResult.Eagain
    doAssert sendAllBlocking(fd, encodeMessage(MessageKind.Hello, 0, encodeHello("new preview")))
    session.poll(nil)
    var decoder: FrameDecoder
    proc receive(): WireMessage =
      for _ in 0 ..< 20:
        let message = decoder.tryTake()
        if message.isSome: return message.get
        if tryRecv(fd, decoder) == RecvResult.Eagain: discard pollFd(fd, PollIn, 50)
      raise newException(StreamError, "client greeting was not forwarded")
    doAssert receive().kind == MessageKind.Hello
    let viewport = receive()
    doAssert viewport.kind == MessageKind.Viewport and viewport.seq == 1
    doAssert decodeViewport(viewport.payload).w == 320
