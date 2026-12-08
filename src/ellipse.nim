import ellipse/applications

plugin Test:
  proc draw(app: Application) =
    app.artist2D.fillRect(rect(480, 270, 320, 180), color(0.32, 0.75, 1.0))

when isMainModule:
  startApplication()
