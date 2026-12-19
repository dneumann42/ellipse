import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

plugin HotloadFixture:
  proc draw(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.gui.build:
      Label(ui, "hotload fixture v1", size = 24, height = 34)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "hotload-fixture", title: "Hotload Fixture", size: vec2(640, 480)))
