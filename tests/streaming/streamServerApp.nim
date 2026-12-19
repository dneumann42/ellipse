import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

var clicks = 0

plugin StreamFixture:
  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    let bumpButton = Button(widgetId("bump"), "bump"):
      event Pressed:
        inc clicks
        stderr.writeLine("FIXTURE CLICK " & $clicks)
    root = ui.build:
      column([
        Label( "stream fixture clicks=" & $clicks),
        bumpButton
      ], gap = 8'px, padding = 12'px)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "stream-fixture", title: "Stream Fixture", size: vec2(640, 480)))
