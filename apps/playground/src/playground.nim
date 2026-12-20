import ellipse/applications
import ellipse/streaming/serverPlugin
import ./playground/views

plugin Playground:
  var state = initPlayground()

  proc load(app: var Application; state: var Playground) =
    discard app.setWindowTitle("Ellipse Playground")

  proc buildUi(ui: var WidgetUi, root: var WidgetNode,
               state: var Playground) =
    root = ui.build:
      PlaygroundApp(state)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "ellipse-playground",
    title: "Ellipse Playground", size: vec2(1280, 720)))
