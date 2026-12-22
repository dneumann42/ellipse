import sdl3

proc initEllipseVideo*(offscreen = false): bool =
  ## Linux desktop windows always use Wayland. An offscreen context is
  ## reserved for rendering without a desktop window.
  let driver = if offscreen: "offscreen"
               elif defined(linux): "wayland"
               else: ""
  if driver.len > 0:
    let active = getCurrentVideoDriver()
    if active != nil and $active != driver:
      return setError("Ellipse requires the %s video driver; SDL already initialized %s",
        driver.cstring, active)
    discard setHintWithPriority(HINT_VIDEO_DRIVER, driver.cstring, HINT_OVERRIDE)
  discard setHint(HINT_PEN_MOUSE_EVENTS, "0")
  discard setHint(HINT_PEN_TOUCH_EVENTS, "0")
  if not initSubSystem(INIT_VIDEO): return false
  if driver.len > 0 and $getCurrentVideoDriver() != driver:
    quitSubSystem(INIT_VIDEO)
    return setError("Ellipse could not initialize the %s video driver", driver.cstring)
  true
