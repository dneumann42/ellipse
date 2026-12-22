import std/[os, tables, tempfiles]
import sdl3
import ellipse/applications
import ellipse/ui/widgets

let saveId = widgetId("test/save")
var probePoint: Vec2
var boundsReady = false
var checkNow = false
var checked = false
var panelShown = false
var tipPresent = false
var tipHoverAnchor = WidgetId()
var targetWindow: WindowID

proc pusher() {.thread.} =
  var spins = 0
  while not boundsReady and spins < 500:
    sleep(10)
    inc spins
  var motion: Event
  motion.type = EVENT_MOUSE_MOTION
  motion.motion.windowID = targetWindow
  motion.motion.x = cfloat(probePoint.x)
  motion.motion.y = cfloat(probePoint.y)
  discard pushEvent(motion)
  for i in 0 ..< 6:
    sleep(200)
    discard pushEvent(motion)
  sleep(1200)
  checkNow = true
  var wake: Event
  wake.type = EVENT_USER
  wake.user.windowID = targetWindow
  discard pushEvent(wake)

plugin TipLoop:
  proc load(app: var Application, ui: var WidgetUi) =
    targetWindow = getWindowID(app.window)

  proc update(app: var Application, ui: var WidgetUi) =
    if checkNow and not checked:
      checked = true
      panelShown = ui.gui.layerPanel(tipKey(saveId)).isSome
      tipPresent = ui.tips.getOrDefault(saveId).body != nil
      tipHoverAnchor = ui.lastTipAnchor
      stderr.writeLine("TIPLOOP panel=", panelShown, " registered=", tipPresent,
        " hoverAnchor=", tipHoverAnchor.widgetIdLabel)
      app.stop()

  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    let btn = Button(saveId, "Save", width = px(120), height = px(32))
    tooltip(saveId, "Save the world")
    root = ui.build:
      column([btn], gap = 8'px, padding = px(20))

  proc draw(ui: var WidgetUi) =
    let bounds = ui.gui.widgetBounds(saveId)
    if bounds.isSome and not boundsReady:
      probePoint = bounds.get.xy + bounds.get.wh * 0.5'f32
      boundsReady = true

when isMainModule:
  let temp = createTempDir("ellipse-tiploop-", "")
  putEnv("XDG_DATA_HOME", temp)
  putEnv("SDL_VIDEODRIVER", "offscreen")
  var pusherThread: Thread[void]
  createThread(pusherThread, pusher)
  startApplication(ApplicationConfig(applicationId: "ellipse-tiploop-test",
    title: "Tooltip loop test", size: vec2(640, 480)))
  joinThread(pusherThread)
  removeDir(temp)
  doAssert checked, "loop never reached the check"
  doAssert tipPresent, "tip was never registered"
  doAssert panelShown, "tip panel never appeared in the real app loop"
  echo "TIPLOOP_OK"