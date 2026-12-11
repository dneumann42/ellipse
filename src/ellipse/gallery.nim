import ./applications
import ./gallery/views

plugin Gallery:
  var gallery = initGallery()

  proc load(app: var Application) =
    discard app.setWindowTitle("Widget Gallery")

  proc draw(ui: var WidgetUi, root: var WidgetNode, gallery: var Gallery) =
    root = ui.gui.build:
      GalleryApp(ui, gallery)

when isMainModule:
  startApplication()
