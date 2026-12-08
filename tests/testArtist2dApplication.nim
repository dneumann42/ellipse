import ellipse/applications

plugin Artist2DSmoke:
  proc draw(app: var Application) =
    doAssert app.artist2D != nil
    app.artist2D.fillRect(rect(0, 0, 1280, 720), color(0.1, 0.2, 0.3))
    app.stop()

when isMainModule:
  startApplication()
