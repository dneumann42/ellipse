## Embedder-driven host for the Owl ABI; headless mode feeds frames
## from the simInputs queue instead of SDL.

import std/[math, monotimes, options, os]
import sdl3
import vmath
import bumpy
import chroma
import ../applications
import ../platform/cursors
import ../platform/fdwatch
import ../ui/widgets/[context, popups, tooltip, debugOverlay]
import ../drawing/artist2d

export applications

const
  OwlDefaultFont = staticRead("../../../assets/fonts/inter/Inter-Regular.ttf")
  OwlSymbolFont = staticRead("../../../assets/fonts/dejavu/DejaVuSans-Symbols.ttf")
  OwlIconFont = staticRead("../../../assets/fonts/lucide/lucide.ttf")

type
  OwlHost* = ref object
    app*: Application
    ui*: WidgetUi
    headless*: bool
    quit*: bool
    building*: bool
    needsDamage*: bool
    viewportW*, viewportH*: float32
    curInput: WidgetInput
    simInputs*: seq[WidgetInput]
    simQuit*: bool
    canvas: Canvas
    canvasW*, canvasH*: int
    canvasScale*: float32
    drawable, paintedExtent: Vec2
    savedLayout: ptr LayoutState
    savedEvents: ptr EventState
    savedUi: WidgetUi
    layoutActive: bool

proc refreshWindowSize(h: OwlHost) =
  if h.headless: return
  try:
    let size = h.app.artist2D.windowSize()
    if size.x > 0 and size.y > 0:
      h.viewportW = size.x
      h.viewportH = size.y
  except CatchableError:
    discard

proc viewportRect(h: OwlHost): bumpy.Rect =
  bumpy.rect(0'f32, 0'f32, h.viewportW, h.viewportH)

proc newOwlHost*(appId, title: string; width, height: float32;
                    layer = LayerConfig();
                    primaryFont = ""; iconFont = ""; boldFont = ""): OwlHost =
  result = OwlHost(viewportW: width, viewportH: height, ui: newWidgetUi())
  result.app = createApplication(ApplicationConfig(
    applicationId: appId, title: title, size: vec2(width, height),
    layer: layer))
  let artist = result.app.artist2D
  let primaryData = if primaryFont.len > 0: readFile(primaryFont)
                    else: OwlDefaultFont
  var fallbacks: seq[string] = @[]
  if boldFont.len > 0: fallbacks.add readFile(boldFont)
  fallbacks.add OwlSymbolFont
  let iconData = if iconFont.len > 0: @[readFile(iconFont)]
                 else: @[OwlIconFont]
  result.ui.font = artist.loadWidgetFontData(primaryData,
    fallbacks = fallbacks, icons = iconData)
  if getEnv("ELLIPSE_OWL_TRACE").len > 0:
    stderr.writeLine("owl-host font loaded, width A=",
      result.ui.font.textWidth("A", 16))
  result.ui.externalOverlays.enabled = true
  result.ui.externalOverlays.parentWindow = result.app.window
  result.ui.theme = darkWidgets()
  result.ui.tipDelay = DefaultTipDelay
  discard startTextInput(result.app.window)
  activateCursors()
  if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
    result.ui.gui.debug = true
  result.refreshWindowSize()

proc newOwlHostHeadless*(width, height: float32): OwlHost =
  result = OwlHost(headless: true, viewportW: width, viewportH: height,
                  ui: newWidgetUi())
  result.ui.theme = darkWidgets()
  result.ui.tipDelay = DefaultTipDelay

proc eventWait(h: OwlHost; capMs: cint): cint =
  ## Poll block = caller's cap, cut short by wake deadlines / frame requests.
  result = capMs
  if h.ui.gui.frameWanted():
    return 0
  if h.ui.externalOverlays.overlayActive:
    result = if result < 0: 8'i32 else: min(result, 8'i32)
  let now = getMonoTime().ticks
  let overlay = h.ui.debugOverlayWake(now)
  var wake = h.ui.gui.nextWake()
  if overlay.isSome and (wake.isNone or overlay.get < wake.get): wake = overlay
  if wake.isSome:
    let remaining = wake.get - now
    let ms =
      if remaining <= 0: 0'i32
      else: cint(min((remaining + 999_999) div 1_000_000,
                     int64(high(int32))))
    result = if result < 0: ms else: min(result, ms)

proc roundUpCanvas(v: int): int =
  ((max(1, v) + 255) div 256) * 256

proc canvasTarget(needed: int): int =
  roundUpCanvas(needed + max(256, needed div 4))

proc drawableScale(size: (int, int); w, h: float32): float32 =
  if w <= 0 or h <= 0: 1'f32
  else: min(size[0].float32 / w, size[1].float32 / h)

proc ensureCanvas(h: OwlHost) =
  if h.headless: return
  let artist = h.app.artist2D
  var needed = (0, 0)
  try:
    let drawable = artist.drawableSize()
    if drawable.x > 0 and drawable.y > 0:
      needed = (int(drawable.x), int(drawable.y))
  except CatchableError:
    discard
  if needed == (0, 0):
    needed = (max(1, int(ceil(h.viewportW))), max(1, int(ceil(h.viewportH))))
  let extent = vec2(float32(needed[0]), float32(needed[1]))
  if extent != h.drawable:
    h.drawable = extent
    h.ui.gui.requestFrame()
  let ratio = drawableScale(needed, h.viewportW, h.viewportH)
  let tolerance = 1'f32 / max(1'f32, min(h.viewportW, h.viewportH))
  if h.canvas == nil or abs(ratio - h.canvasScale) > tolerance:
    h.canvasScale = ratio
    h.ui.gui.runtime.canvasScale = ratio
    h.ui.gui.damageAll()
    h.ui.gui.requestFrame()
  let w = int(ceil(max(extent.x, h.viewportW * h.canvasScale)))
  let height = int(ceil(max(extent.y, h.viewportH * h.canvasScale)))
  if h.canvas == nil or w > h.canvasW or height > h.canvasH:
    h.canvasW = max(h.canvasW, canvasTarget(w))
    h.canvasH = max(h.canvasH, canvasTarget(height))
    if h.canvas == nil:
      h.canvas = artist.createCanvas(h.canvasW, h.canvasH, Nearest)
    else:
      artist.resize(h.canvas, h.canvasW, h.canvasH)
    h.ui.gui.damageAll()
    h.ui.gui.requestFrame()

proc presentCanvas(h: OwlHost) =
  h.app.artist2D.presentPixelCanvas(h.canvas, h.paintedExtent, h.canvasScale,
    h.ui.theme.background)

proc activateBuild(h: OwlHost) =
  ## Enter the layout ctx gui.build would provide; without it focus
  ## registration silently no-ops.
  let prev = activateLayout(h.ui.gui.runtime.layout)
  h.savedLayout = prev.layout
  h.savedEvents = prev.events
  h.savedUi = pushActiveUi(h.ui)
  h.layoutActive = true

proc deactivateBuild(h: OwlHost) =
  if h.layoutActive:
    deactivateLayout((layout: h.savedLayout, events: h.savedEvents))
    popActiveUi(h.savedUi)
    h.layoutActive = false

proc pollFrame*(h: OwlHost; timeoutMs: cint): bool =
  ## timeoutMs -1 = forever; false = quitting.
  if h.quit: return false
  if h.headless:
    if h.simQuit: return false
    var input: WidgetInput
    if h.simInputs.len > 0:
      input = h.simInputs[0]
      h.simInputs.delete(0)
    else:
      input = WidgetInput(pointer: h.curInput.pointer)
    h.curInput = input
    if h.needsDamage:
      h.ui.gui.damageAll()
      h.needsDamage = false
    h.ui.beginWidgets(h.viewportRect, h.viewportRect, input)
    h.building = true
    h.activateBuild()
    return true
  var input = h.curInput
  while not h.quit:
    clearGuiEdges(input)
    var ev: Event
    var parentPointerChanged = false
    let wait = h.eventWait(timeoutMs)
    if waitEventTimeout(ev, wait):
      while true:
        if ev.isPointerEvent: parentPointerChanged = true
        if (ev.isDisplayChange or ev.type == EVENT_WINDOW_DISPLAY_CHANGED) and
            h.ui.externalOverlays.overlayActive:
          h.ui.externalOverlays.displaysChanged = true
        case ev.type
        of EVENT_QUIT:
          h.quit = true
        of EVENT_WINDOW_CLOSE_REQUESTED:
          if ev.window.windowID == getWindowID(h.app.window):
            h.quit = true
        of EVENT_KEY_DOWN, EVENT_KEY_UP:
          if ev.key.scancode == SCANCODE_F12 and
              ev.key.windowID == getWindowID(h.app.window):
            if ev.type == EVENT_KEY_DOWN and not ev.key.repeat:
              h.ui.gui.debug = not h.ui.gui.debug
          else:
            discard applySdlEvent(input, ev, getWindowID(h.app.window))
        of EVENT_WINDOW_MOUSE_ENTER:
          if ev.window.windowID == getWindowID(h.app.window):
            cursorPointerEntered()
            discard applySdlEvent(input, ev, getWindowID(h.app.window))
        of EVENT_WINDOW_MOUSE_LEAVE:
          if ev.window.windowID == getWindowID(h.app.window):
            cursorPointerLeft()
            discard applySdlEvent(input, ev, getWindowID(h.app.window))
        of EVENT_WINDOW_EXPOSED:
          if ev.window.windowID == getWindowID(h.app.window):
            h.ui.gui.requestFrame()
        of EVENT_WINDOW_RESIZED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
          if ev.window.windowID == getWindowID(h.app.window):
            h.ui.gui.requestFrame()
        of EVENT_USER:
          if ev.user.code == FdWakeCode:
            runReadyFds()
          else:
            h.ui.gui.requestFrame()
        else:
          discard applySdlEvent(input, ev, getWindowID(h.app.window))
        if not pollEvent(ev): break
    if h.quit: return false
    h.curInput = input
    discard h.app.pollLayer()
    let oldSize = (h.viewportW, h.viewportH)
    h.refreshWindowSize()
    if (h.viewportW, h.viewportH) != oldSize or h.needsDamage:
      if h.needsDamage: h.ui.gui.damageAll()
      h.ui.gui.requestFrame()
      h.needsDamage = false
    h.ensureCanvas()
    let overlayChanged = h.ui.pollExternalOverlays(input, parentPointerChanged)
    h.ui.routeInput(input)
    syncCursor(h.ui)
    if timeoutMs >= 0 or overlayChanged or h.ui.gui.frameWanted(): break
    if h.paintedExtent.x > 0 and h.ui.debugOverlayDue(getMonoTime().ticks):
      let artist = h.app.artist2D
      artist.beginFrame()
      h.presentCanvas()
      h.ui.drawDebugOverlay(artist, h.viewportRect)
      if not artist.endFrame() or artist.lastFrameStats.windowExtentChanged:
        h.ui.retryDebugOverlay(getMonoTime().ticks)
    input = h.curInput
  if h.quit: return false
  h.ui.beginWidgets(h.viewportRect, h.viewportRect, input)
  h.building = true
  h.activateBuild()
  if getEnv("ELLIPSE_OWL_TRACE").len > 0:
    stderr.writeLine("owl-host poll frame=", h.ui.gui.frameIndex,
      " vp=", h.viewportW, "x", h.viewportH,
      " fontNil=", h.ui.font.isNil,
      " widthA=", h.ui.font.textWidth("A", 16))
  true

proc presentFrame*(h: OwlHost; root: WidgetNode) =
  ## Headless: resolve layout only, so bounds are queryable.
  h.deactivateBuild()
  if h.headless:
    h.ui.gui.resolveOnly(root)
    h.building = false
    return
  let artist = h.app.artist2D
  h.ui.buildWidgetPopups()
  h.ui.gui.resolveOnly(root)
  let requested = h.ui.gui.takePresent()
  let hasDamage = h.ui.gui.runtime.hasDamage()
  let uiPresent = requested or hasDamage
  var presented = false
  if uiPresent or h.ui.debugOverlayDue(getMonoTime().ticks):
    artist.beginFrame()
    let bg = h.ui.theme.background
    try:
      if hasDamage:
        discard h.ui.gui.paintResolvedDamage(artist, h.canvas,
          if bg.a >= 1: some(bg) else: none(chroma.Color))
      h.paintedExtent = h.drawable
      h.presentCanvas()
      h.ui.drawDebugOverlay(artist, h.viewportRect)
    except CatchableError:
      artist.cancelFrame()
      raise
    presented = artist.endFrame()
    if presented:
      if uiPresent or artist.lastFrameStats.windowExtentChanged:
        h.ui.recordGuiPresent(artist, getMonoTime().ticks)
    elif uiPresent:
      if hasDamage: h.ui.gui.runtime.restorePaintDamage()
      h.ui.gui.requestFrame()
    else:
      h.ui.retryDebugOverlay(getMonoTime().ticks)
  h.ui.renderExternalOverlays(artist, h.app.window)
  if getEnv("ELLIPSE_OWL_TRACE").len > 0:
    stderr.writeLine("owl-host present frame=", h.ui.gui.frameIndex,
      " presented=", presented, " events=", h.ui.gui.eventLog().len)
  syncCursor(h.ui)
  h.building = false

proc abortFrame*(h: OwlHost) =
  ## Half-built frame after an embedder raise; next poll repaints all.
  if not h.building: return
  h.deactivateBuild()
  h.ui.gui.runtime.abortRun(0)
  h.building = false
  h.needsDamage = true

proc destroyHost*(h: OwlHost) =
  h.ui.externalOverlays.closeOverlays(h.app.artist2D)
  destroyCursors()
  h.app = Application()
