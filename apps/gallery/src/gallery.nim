import ellipse/applications
import ellipse/streaming/serverPlugin
import ./gallery/views

plugin Gallery:
  var gallery = initGallery()

  proc load(app: var Application; gallery: var Gallery) =
    discard app.setWindowTitle("Widget Gallery")
    gallery.overlayMonitors = overlayMonitors()
    new(gallery.overlayFeedback)

  proc draw(ui: var WidgetUi, root: var WidgetNode, gallery: var Gallery) =
    root = currentUi().gui.build:
      GalleryApp( gallery)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "gallery", title: "Widget Gallery", size: vec2(1280, 720)))
