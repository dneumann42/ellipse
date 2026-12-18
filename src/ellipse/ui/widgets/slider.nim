## drag/click/arrows (shift = 10x)/wheel. gradient stops paint over
## a checkerboard when translucent, otherwise alpha reads as solid.

import std/[hashes, math, sequtils]
import chroma
import ./context

defineEvent SliderChanged(id: WidgetId, value: float)

const
  sliderHeight* = 32'f32
  trackInset = 9'f32 ## thumb half-width: the track ends inset by this
  trackHeight = 8'f32

func sliderTrack*(bounds: Rect): Rect {.inline.} =
  rect(bounds.x + trackInset, bounds.y + (bounds.h - trackHeight) / 2,
       max(0'f32, bounds.w - 2 * trackInset), trackHeight)

func stoppedColor(stops: openArray[Color]; t: float32): Color =
  if stops.len == 0:
    return color(1, 1, 1)
  let x = clamp(t, 0'f32, 1'f32) * float32(stops.len - 1)
  let i = min(stops.len - 2, int(x))
  let f = x - float32(i)
  let a = stops[i]
  let b = stops[max(i + 1, stops.len - 1)]
  color(a.r + (b.r - a.r) * f, a.g + (b.g - a.g) * f,
        a.b + (b.b - a.b) * f, a.a + (b.a - a.b) * f)

proc paintCheckerboard*(artist: Artist2D; bounds: Rect;
                        light, dark: Color; cell = 8'f32) =
  if bounds.w <= 0 or bounds.h <= 0 or cell <= 0:
    return
  artist.fillRect(bounds, light)
  var y = bounds.y
  var row = 0
  while y < bounds.y + bounds.h:
    var x = bounds.x + (if row mod 2 == 0: cell else: 0'f32)
    while x < bounds.x + bounds.w:
      let w = min(cell, bounds.x + bounds.w - x)
      let h = min(cell, bounds.y + bounds.h - y)
      artist.fillRect(rect(x, y, w, h), dark)
      x += cell * 2
    y += cell
    inc row

proc sliderPaint(artist: Artist2D; bounds: Rect; theme: WidgetTheme;
                 fraction: float32; stops: seq[Color];
                 enabled, focused, hovered, dragging: bool) =
  let track = sliderTrack(bounds)
  if track.w <= 0:
    return
  let translucent = stops.anyIt(it.a < 0.999'f32)
  if stops.len > 0:
    if translucent:
      artist.paintCheckerboard(track, theme.field, theme.border)
    # vertex colors are premultiplied in the shader, so this blends over the checker
    let segments = 48
    var vertices: seq[Vertex2D]
    var indices: seq[uint32]
    for i in 0 .. segments:
      let t = float32(i) / float32(segments)
      let ink = stoppedColor(stops, t)
      let x = track.x + t * track.w
      vertices.add Vertex2D(position: vec2(x, track.y), color: ink)
      vertices.add Vertex2D(position: vec2(x, track.y + track.h), color: ink)
      if i < segments:
        let b = uint32(vertices.len - 2)
        indices.add b
        indices.add b + 1
        indices.add b + 2
        indices.add b + 1
        indices.add b + 3
        indices.add b + 2
    artist.drawMesh(vertices, indices)
    artist.strokeRoundedRect(track, track.h / 2, theme.border, 1)
  else:
    artist.fillRoundedRect(track, track.h / 2, theme.field)
    artist.strokeRoundedRect(track, track.h / 2, theme.border, 1)
    let fillW = track.w * clamp(fraction, 0'f32, 1'f32)
    if fillW > 0:
      artist.fillRoundedRect(rect(track.x, track.y, fillW, track.h),
                             track.h / 2, theme.accent)
  let thumbW = 16'f32
  let thumbH = min(bounds.h - 6, 24'f32)
  let thumbX = clamp(track.x + fraction * track.w - thumbW / 2,
                     bounds.x + 1, bounds.x + bounds.w - thumbW - 1)
  let thumb = rect(thumbX, bounds.y + (bounds.h - thumbH) / 2, thumbW, thumbH)
  let thumbInk = if not enabled: theme.muted
                 elif focused or dragging: theme.accent
                 elif hovered: theme.border
                 else: theme.field
  artist.fillRoundedRect(thumb, 4, thumbInk)
  artist.strokeRoundedRect(thumb, 4,
    if focused or dragging: theme.accent else: theme.border, 1)

widget Slider(ui: var WidgetUi, key: string, value: var float,
              minimum = 0.0, maximum = 1.0, step = 0.0,
              width = Length(), enabled = true,
              stops = newSeq[Color]()) -> WidgetNode {.Focusable.}:
  ## step 0 = continuous, keys move 1% of range. `stops` = gradient track
  emits SliderChanged
  let enabled = enabled and ui.visualState(id, enabled) != wsDisabled
  let original = value
  if classify(value) in {fcNan, fcInf, fcNegInf}:
    value = minimum
  let range = maximum - minimum
  let keyUnit = if step > 0: step else: range / 100
  proc quantize(v: float): float =
    var snapped = clamp(v, minimum, maximum)
    if step > 0 and range > 0:
      snapped = clamp(minimum + round((snapped - minimum) / step) * step,
                      minimum, maximum)
    snapped
  let bounds = ui.gui.widgetBounds(id)
  if enabled and range > 0:
    # pressIn/capturing even before first layout: registers the
    # PressBox wake, else dead until other input happens to rerun it
    let track = if bounds.isSome: sliderTrack(bounds.get) else: Rect()
    proc fractionAt(point: Vec2): float =
      clamp((point.x.float64 - track.x.float64) / track.w.float64, 0.0, 1.0)
    let press = ui.pressIn(id)
    if press.isSome and bounds.isSome:
      ui.pointerUsed = true
      ui.capture(id, ckEwResize)
      value = quantize(minimum + fractionAt(press.get) * range)
    else:
      let held = ui.capturing(id)
      if held.isSome and bounds.isSome and track.w > 0:
        value = quantize(minimum + fractionAt(held.get) * range)
    if focused(id):
      for stroke in ui.input.keys:
        let unit = keyUnit * (if stroke.shift: 10.0 else: 1.0)
        case stroke.kind
        of Left, Down: value = quantize(value - unit)
        of Right, Up: value = quantize(value + unit)
        of PageDown: value = quantize(value - range / 10)
        of PageUp: value = quantize(value + range / 10)
        of Home: value = minimum
        of End: value = maximum
        else: discard
    let wheel = ui.takeWheelOver(id)
    if wheel.y != 0:
      let unit = keyUnit * (if keyHeld(LShift) or keyHeld(RShift): 10.0 else: 1.0)
      value = quantize(value + (if wheel.y > 0: unit else: -unit))
  if value != original:
    emit SliderChanged(id: id, value: value)
  # don't clamp/quantize on render: a picker deriving values from a
  # color would rewrite it every frame (341.88 snapping to 342).
  # paint uses the clamped copy; only interaction writes back. Clamp
  # after interaction so the thumb moves on the click frame itself,
  # not a frame later (a stationary hold reruns nothing until release).
  let clampedValue = clamp(value, minimum, maximum)
  if enabled and not ui.cursorSuppressed(): ui.noteCursor(id, ckEwResize)
  let fraction = (if range > 0: float32((clampedValue - minimum) / range) else: 0'f32)
  let stopsSnapshot = stops
  var stopsHash = hash(stops.len)
  for stop in stopsSnapshot:
    stopsHash = stopsHash !& hash((stop.r, stop.g, stop.b, stop.a))
  let isFocused = focused(id)
  let isHovered = ui.hovered(id)
  let isDragging = enabled and ui.visualState(id, enabled) == wsDepressed
  let paintStops = stopsSnapshot
  let themeSnapshot = ui.theme
  let signature = hash((int(fraction * 1000), stopsHash, enabled, isFocused,
    isHovered, isDragging,
    themeSnapshot.field.r, themeSnapshot.field.g, themeSnapshot.field.b,
    themeSnapshot.border.r, themeSnapshot.border.g, themeSnapshot.border.b,
    themeSnapshot.accent.r, themeSnapshot.accent.g, themeSnapshot.accent.b,
    themeSnapshot.muted.r, themeSnapshot.muted.g, themeSnapshot.muted.b))
  let command = CustomDraw(signature: signature,
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.sliderPaint(bounds, themeSnapshot, fraction, paintStops, enabled,
                         isFocused, isHovered, isDragging))
  let boxWidth = if width.isSet: width else: px(180)
  ui.gui.build:
    box(id, id = id, width = boxWidth, height = px(sliderHeight), shrink = 0):
      command
      if isFocused:
        outline(ui.theme.accent)
