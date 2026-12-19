import std/[options, os, strutils, tempfiles]
import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

when defined(posix):
  import std/posix
  import ellipse/platform/fdwatch
  var wakePipe: array[2, cint]
  var sawFdWake: bool

let probe = widgetId("phase-probe")
var updates, builds, draws, presents: int
var lastBuildUpdate: int
var sawIdle, stoppedOnActiveFrame: bool

plugin UiPhases:
  proc load(ui: var WidgetUi) =
    when defined(posix):
      doAssert posix.pipe(wakePipe) == 0
      let target = ui
      doAssert watchFd(wakePipe[0], proc() =
        var signal: byte
        doAssert posix.read(wakePipe[0], addr signal, 1) == 1
        sawFdWake = true
        target.gui.requestFrame())

  proc update(app: var Application, ui: var WidgetUi) =
    inc updates
    doAssert updates <= 20, "the widget loop did not finish its idle and wake sequence"
    if sawIdle:
      when defined(posix):
        if not sawFdWake: return
      doAssert ui.gui.widgetFrameOpen()
      stoppedOnActiveFrame = true
      app.stop()
    elif not ui.gui.widgetFrameOpen():
      doAssert presents > 0 and builds == presents
      sawIdle = true
      when defined(posix):
        var signal = 1'u8
        doAssert posix.write(wakePipe[1], addr signal, 1) == 1
      else:
        ui.gui.requestFrame()

  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    doAssert not sawIdle
    doAssert updates > lastBuildUpdate
    lastBuildUpdate = updates
    inc builds
    if builds == 1:
      ui.messageBox("Built before draw", ["OK"])
    root = ui.build:
      box(probe, width = 80'px, height = 40'px, id = probe):
        fill(color(0.2, 0.4, 0.6))

  proc draw(ui: var WidgetUi) =
    inc draws
    doAssert not sawIdle
    doAssert draws == builds and lastBuildUpdate == updates
    doAssert ui.gui.widgetBounds(probe).isSome
    doAssert ui.gui.modalOpen()
    var rejected = false
    try:
      discard ui.build:
        Label("Too late")
    except ValueError as error:
      rejected = "buildUi" in error.msg
    doAssert rejected

  proc afterPresent() =
    inc presents

  proc unload() =
    when defined(posix):
      unwatchFd(wakePipe[0])
      discard posix.close(wakePipe[0])
      discard posix.close(wakePipe[1])
      doAssert sawFdWake
    doAssert sawIdle and stoppedOnActiveFrame
    doAssert builds == draws and draws == presents

when isMainModule:
  let temp = createTempDir("ellipse-ui-phases-", "")
  putEnv("XDG_DATA_HOME", temp)
  startApplication(ApplicationConfig(applicationId: "ellipse-ui-phases-test",
    title: "UI phase test", size: vec2(640, 480), streamSocket: temp / "ui.sock"))
  removeDir(temp)
