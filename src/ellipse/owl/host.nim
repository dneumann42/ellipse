## Embedder-driven host for the Owl ABI; headless mode feeds frames
## from the simInputs queue instead of SDL.

import std/[monotimes, options, os]
import sdl3
import vmath
import bumpy
import chroma
import ../applications
import ../input/sdlKeyEvents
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
    savedLayout: ptr LayoutState
    savedEvents: ptr EventState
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
  result = OwlHost(viewportW: width, viewportH: height)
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
  result.ui.theme = darkWidgets()
  result.ui.tipDelay = defaultTipDelay
  discard startTextInput(result.app.window)
  activateCursors()
  if getEnv("ELLIPSE_DEBUG").len > 0 and getEnv("ELLIPSE_DEBUG") != "0":
    result.ui.gui.debug = true
  result.refreshWindowSize()

proc newOwlHostHeadless*(width, height: float32): OwlHost =
  result = OwlHost(headless: true, viewportW: width, viewportH: height)
  result.ui.theme = darkWidgets()
  result.ui.tipDelay = defaultTipDelay

proc readInputEvent(h: OwlHost; ev: Event; input: var WidgetInput): bool =
  let target = getWindowID(h.app.window)
  template point(x, y: float32): Vec2 = vec2(x, y)
  case ev.type
  of EVENT_MOUSE_MOTION:
    if ev.motion.windowID == target:
      input.pointer = point(ev.motion.x, ev.motion.y)
      return true
  of EVENT_MOUSE_BUTTON_DOWN, EVENT_MOUSE_BUTTON_UP:
    if ev.button.windowID == target:
      let location = point(ev.button.x, ev.button.y)
      let button =
        if ev.button.button == BUTTON_LEFT: pbLeft
        elif ev.button.button == BUTTON_MIDDLE: pbMiddle
        elif ev.button.button == BUTTON_RIGHT: pbRight
        else: pbOther
      input.pointer = location
      if ev.type == EVENT_MOUSE_BUTTON_DOWN:
        input.pressedButton = button
        if button == pbLeft:
          input.held = true
          input.pressed = some(location)
        elif button == pbMiddle:
          input.middleHeld = true
      else:
        input.releasedButton = button
        if button == pbLeft:
          input.held = false
          input.pointerReleased = some(location)
        elif button == pbMiddle:
          input.middleHeld = false
      return true
  of EVENT_MOUSE_WHEEL:
    if ev.wheel.windowID == target:
      let direction = if ev.wheel.direction == MOUSEWHEEL_FLIPPED: -1'f32 else: 1'f32
      input.pointer = point(ev.wheel.mouse_x, ev.wheel.mouse_y)
      input.wheel += vec2(ev.wheel.x, ev.wheel.y) * direction
      return true
  of EVENT_WINDOW_FOCUS_LOST:
    if ev.window.windowID == target:
      input.held = false
      input.middleHeld = false
      return true
  of EVENT_TEXT_INPUT:
    if ev.text.windowID == target and not ev.text.text.isNil:
      let text = $ev.text.text
      if text.len > 0:
        input.keys.add KeyEvent(kind: Text, text: text)
      return true
  of EVENT_KEY_DOWN:
    if ev.key.windowID == target:
      let evKey = keyEventFor(ev.key.scancode, ev.key.mod)
      if evKey.kind != None:
        input.keys.add evKey
      return true
  of EVENT_KEY_UP:
    if ev.key.windowID == target:
      let evKey = keyEventFor(ev.key.scancode, ev.key.mod)
      if evKey.kind != None:
        input.released.add evKey
      return true
  else: discard
  false

proc eventWait(h: OwlHost; capMs: cint): cint =
  ## Poll block = caller's cap, cut short by wake deadlines / frame requests.
  result = capMs
  if h.ui.gui.frameWanted():
    return 0
  if h.ui.debugOverlayLive:
    result = if result < 0: 16'i32 else: min(result, 16'i32)
  let wake = h.ui.gui.nextWake()
  if wake.isSome:
    let remaining = wake.get - getMonoTime().ticks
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
  let ratio = drawableScale(needed, h.viewportW, h.viewportH)
  let drift = h.canvasScale > 0 and
    abs(ratio - h.canvasScale) > 0.01'f32 * h.canvasScale
  let outgrown = needed[0] > h.canvasW or needed[1] > h.canvasH
  if h.canvas == nil or outgrown or drift:
    let w = max(h.canvasW, canvasTarget(needed[0]))
    let ht = max(h.canvasH, canvasTarget(needed[1]))
    if h.canvas == nil:
      h.canvas = artist.createCanvas(w, ht)
    else:
      artist.resize(h.canvas, w, ht)
    h.canvasW = w
    h.canvasH = ht
    h.canvasScale = ratio
    h.ui.gui.runtime.canvasScale = ratio
    h.ui.gui.damageAll()
    h.ui.gui.requestFrame()

proc presentCanvas(h: OwlHost) =
  let artist = h.app.artist2D
  let viewport = rect(0'f32, 0'f32, h.viewportW, h.viewportH)
  artist.setTarget(nil, none(chroma.Color),
    some(vec2(h.viewportW, h.viewportH)), some(Stretch))
  let scale = h.ui.gui.runtime.canvasScale
  if scale > 0:
    let region = rect(0'f32, 0'f32,
      min(h.canvasW.float32, h.viewportW * scale),
      min(h.canvasH.float32, h.viewportH * scale))
    artist.draw(h.canvas.texture.sprite(region), viewport)
  else:
    artist.draw(h.canvas, viewport)
proc activateBuild(h: OwlHost) =
  ## Enter the layout ctx gui.build would provide; without it focus
  ## registration silently no-ops.
  let prev = activateLayout(h.ui.gui.runtime.layout)
  h.savedLayout = prev.layout
  h.savedEvents = prev.events
  h.layoutActive = true

proc deactivateBuild(h: OwlHost) =
  if h.layoutActive:
    deactivateLayout((layout: h.savedLayout, events: h.savedEvents))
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
  var input = WidgetInput(pointer: h.curInput.pointer)
  var ev: Event
  var firstWait = true
  while not h.quit:
    let wait = h.eventWait(timeoutMs)
    if waitEventTimeout(ev, wait):
      while true:
        case ev.type
        of EVENT_QUIT:
          h.quit = true
        of EVENT_WINDOW_CLOSE_REQUESTED:
          if ev.window.windowID == getWindowID(h.app.window):
            h.quit = true
        of EVENT_KEY_DOWN:
          if ev.key.scancode == SCANCODE_F12 and
              ev.key.windowID == getWindowID(h.app.window):
            h.ui.gui.debug = not h.ui.gui.debug
          else:
            discard h.readInputEvent(ev, input)
        of EVENT_WINDOW_MOUSE_ENTER:
          if ev.window.windowID == getWindowID(h.app.window):
            cursorPointerEntered()
        of EVENT_WINDOW_MOUSE_LEAVE:
          if ev.window.windowID == getWindowID(h.app.window):
            cursorPointerLeft()
        of EVENT_WINDOW_EXPOSED:
          h.ui.gui.damageAll()
          h.ui.gui.requestFrame()
        of EVENT_WINDOW_RESIZED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
          h.ui.gui.damageAll()
          h.ui.gui.requestFrame()
        of EVENT_USER:
          if ev.user.code == fdWakeCode:
            runReadyFds()
          h.ui.gui.requestFrame()
        else:
          discard h.readInputEvent(ev, input)
        if not pollEvent(ev): break
      break
    if wait >= 0: break
    if firstWait:
      firstWait = false
      continue
    break
  if h.quit: return false
  h.curInput = input
  discard h.app.pollLayer()
  let oldSize = (h.viewportW, h.viewportH)
  h.refreshWindowSize()
  if (h.viewportW, h.viewportH) != oldSize:
    h.ui.gui.damageAll()
    h.ui.gui.requestFrame()
  if h.needsDamage:
    h.ui.gui.damageAll()
    h.needsDamage = false
  h.ensureCanvas()
  h.ui.routeInput(input)
  syncCursor(h.ui)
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
  if h.ui.messages.len > 0 or h.ui.toasts.len > 0 or h.ui.hasTooltips():
    discard h.ui.gui.build:
      PopupLayer(h.ui)
  h.ensureCanvas()
  artist.beginFrame()
  let bg = h.ui.theme.background
  try:
    discard h.ui.gui.renderDamage(artist, h.canvas, root,
      if bg.a >= 1: some(bg) else: none(chroma.Color))
    h.presentCanvas()
    h.ui.drawDebugOverlay(artist, h.viewportRect)
  except CatchableError:
    artist.cancelFrame()
    raise
  let presented = artist.endFrame()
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
  destroyCursors()
  h.app = Application()