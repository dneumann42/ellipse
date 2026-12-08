import ellipse_ui

var clicks = 0

proc view() =
  clay "app", col(width = grow(), height = grow(), alignX = centerX,
      padding = padAll(32)).bg(bgColor):
    clay "page", col(width = grow(max = 640), height = fit(), gap = 10,
        alignX = centerX):
      heading("{{TITLE}}", 1)
      bodyText("A small ellipse_ui app: state lives in module vars, the view is redrawn every frame.")
      clay "counter", row(width = grow(), height = fit(), gap = 12,
          alignY = centerY):
        text($clicks, 48)
        if button(hashId("inc"), "Click", height = fixedPx(44)):
          inc clicks

when isMainModule:
  run App(window: WindowConfig(title: "{{TITLE}}"), view: view)
