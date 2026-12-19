import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets
import ellipse/ui/watched

var count = watched(0)
var word = watched("hotload me")
var headlineSize = watched(84.0)
var stepSize = watched(1.0)

widget PlaygroundBody(ui: var WidgetUi) -> WidgetNode:
  watches count, word, headlineSize, stepSize
  var minus, plus, reset = false
  let decButton = Button(widgetId("pg/dec"), ui, "− Decrease"):
    event Pressed:
      minus = true
  let incButton = Button(widgetId("pg/inc"), ui, "+ Increase"):
    event Pressed:
      plus = true
  let resetButton = Button(widgetId("pg/reset"), ui, "Reset"):
    event Pressed:
      reset = true
  if plus:
    count := count.value + int(stepSize.value)
  if minus:
    count := count.value - int(stepSize.value)
  if reset:
    count := 0
  let stepSlider = stepSize.bound(v):
    Slider(widgetId("pg/step"), ui, "pg/step", v, 1.0, 10.0, 1.0, width = 280'px)
  let sizeSlider = headlineSize.bound(v):
    Slider(widgetId("pg/size"), ui, "pg/size", v, 36.0, 140.0, 2.0, width = 280'px)
  let wordField = word.bound(v):
    TextField(widgetId("pg/word"), ui, v, "Type something…", width = 360)
  ui.gui.build:
    column([
      Label(ui, "ELLIPSE PLAYGROUND", size = 13, muted = true, height = 20),
      Label(ui, $count.value, size = headlineSize.value,
        height = headlineSize.value + 16),
      row([decButton, incButton, resetButton], gap = 12'px),
      Labeled(ui, "Step", stepSlider),
      Labeled(ui, "Headline size", sizeSlider),
      wordField,
      column([
        Label(ui, word.value, size = 12, muted = true, height = 18),
        Label(ui, word.value, size = 18, height = 26),
        Label(ui, word.value, size = 28, height = 38),
        Label(ui, word.value, size = 44, height = 56),
        Label(ui, word.value, size = 68, height = 84)
      ], gap = 4'px, align = AlignStart),
      Label(ui, "Edit this file and save — in hotload mode the window reloads itself.",
        size = 13, muted = true, height = 20)
    ], gap = 18'px, padding = 36'px, align = AlignCenter)

plugin Playground:
  proc draw(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.gui.build:
      PlaygroundBody(ui)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "ellipse-playground", title: "Ellipse Playground",
    size: vec2(1280, 720)))
