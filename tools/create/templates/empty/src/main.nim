import ellipse_ui

proc view() =
  clay "app", col(width = grow(), height = grow(), alignX = centerX,
      padding = padAll(32)).bg(bgColor):
    clay "page", col(width = grow(max = 640), height = fit(), gap = 10,
        alignX = centerX):
      heading("{{TITLE}}", 1)
      bodyText("Hello from ellipse. Edit src/main.nim and rebuild to see changes.")

when isMainModule:
  run App(window: WindowConfig(title: "{{TITLE}}"), view: view)
