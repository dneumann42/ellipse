## Win98-style picker. working space is HSL: square is sat(x) x lum(y)
## at the picked hue, and every point is valid sRGB, so no gamut
## mapping / hue shift while dragging. values snapped to the 8-bit
## grid, so hex comparisons stay exact. alpha carried through, shown
## on a checkerboard. click a swatch to pick, Alt+click to store,
## "Add color" appends, "Reset" restores PICO-8. saving to a file
## is the caller's job (see palette.nim).

import std/[hashes, math, options, strutils, tables]
import chroma
import ./[context, button, label, numberField, slider, textField, palette,
         colorMath, tooltip]

defineEvent ColorChanged(id: WidgetId, value: Color)

const achromaticSat = 0.002'f32

proc sanitizeColor(c: Color): Color =
  proc channel(v, fallback: float32): float32 =
    if classify(v.float) in {fcNan, fcInf, fcNegInf}: fallback else: clamp01(v)
  quantize8(color(channel(c.r, 0), channel(c.g, 0), channel(c.b, 0),
                  channel(c.a, 1)))

proc sliderNumberRow(ui: var WidgetUi; key: string; text: string;
                     sliderId, numberId: WidgetId; value: var float;
                     minimum, maximum, step: float;
                     stops: seq[Color]; tip = "";
                     sliderWidth = 0'f32): WidgetNode =
  ## sliderWidth 0 keeps the Slider default (180px); a positive width
  ## sizes the slider box to the caller's row budget so the row fits
  let slider = Slider(sliderId, key & "/slider", value, minimum,
                      maximum, step, stops = stops,
                      width = (if sliderWidth > 0'f32: px(sliderWidth)
                               else: Length())).withSizing(grow = 1)
  let number = NumberField(numberId, key & "/number", value, step,
                           minimum, maximum, decimals = 0,
                           width = 56'f32, stepper = false)
  if tip.len > 0:
    ui.tooltip(sliderId, tip)
    ui.tooltip(numberId, tip)
  row([Label( text, size = 13, muted = true, height = 32).withSizing(shrink = 0),
       slider, number.withSizing(shrink = 0)],
      gap = 8'px, align = AlignCenter)

proc numberFieldWidth(font: WidgetFont; label: string; avail: float32): float32 =
  let labelW = font.textWidth(label, 13'f32) + 20'f32
  clamp(avail - labelW - 6'f32, 36'f32, 64'f32)

proc numberRow(ui: var WidgetUi; key: string; label: string; id: WidgetId;
               value: var float; minimum, maximum: float;
               fieldW: float32; tip = ""): WidgetNode =
  let number = NumberField(id, key, value, 1.0, minimum, maximum,
                           decimals = 0, width = fieldW, stepper = false)
  if tip.len > 0:
    ui.tooltip(id, tip)
  row([Label( label, size = 13, muted = true, height = 32).withSizing(shrink = 0),
       number.withSizing(shrink = 0)], gap = 6'px, align = AlignCenter)

proc numberCell(ui: var WidgetUi; key: string; label: string; id: WidgetId;
                value: var float; minimum, maximum: float;
                tip = ""): WidgetNode =
  let number = NumberField(id, key, value, 1.0, minimum, maximum,
                           decimals = 0, width = 54'f32, stepper = false)
  if tip.len > 0:
    ui.tooltip(id, tip)
  column([Label( label, size = 13, muted = true, height = 22), number],
         gap = 2'px)

proc colorSquarePaint(artist: Artist2D; bounds: Rect; hue, sat, lum, alpha: float32;
                      theme: WidgetTheme) =
  if bounds.w <= 0 or bounds.h <= 0:
    return
  if alpha < 0.999'f32:
    artist.paintCheckerboard(bounds, theme.field, theme.border, 10)
  const cols = 36
  const rows = 36
  var vertices: seq[Vertex2D]
  var indices: seq[uint32]
  for iy in 0 .. rows:
    let L = 1'f32 - float32(iy) / float32(rows)
    for ix in 0 .. cols:
      let S = float32(ix) / float32(cols)
      let ink = setAlpha(hslToSrgb(Hsl(h: hue, s: S, l: L)), alpha)
      vertices.add Vertex2D(
        position: vec2(bounds.x + bounds.w * float32(ix) / float32(cols),
                       bounds.y + bounds.h * float32(iy) / float32(rows)),
        color: ink)
  for iy in 0 ..< rows:
    for ix in 0 ..< cols:
      let a = uint32(iy * (cols + 1) + ix)
      let b = a + uint32(cols + 1)
      indices.add a
      indices.add b
      indices.add a + 1
      indices.add a + 1
      indices.add b
      indices.add b + 1
  artist.drawMesh(vertices, indices)
  artist.strokeRect(bounds, theme.border, 1)
  let marker = vec2(bounds.x + clamp01(sat) * bounds.w,
                    bounds.y + (1 - clamp01(lum)) * bounds.h)
  artist.fillCircle(circle(marker, 7.5'f32), color(1, 1, 1))
  artist.strokeCircle(circle(marker, 7.5'f32), color(0, 0, 0), 1.5'f32)
  artist.fillCircle(circle(marker, 4'f32),
                    hslToSrgb(Hsl(h: hue, s: sat, l: lum)))

proc hueStripPaint(artist: Artist2D; bounds: Rect; hue, alpha: float32;
                   theme: WidgetTheme) =
  if bounds.w <= 12 or bounds.h <= 0:
    return
  let strip = rect(bounds.x + 6, bounds.y, bounds.w - 12, bounds.h)
  if alpha < 0.999'f32:
    artist.paintCheckerboard(strip, theme.field, theme.border, 8)
  const rows = 48
  var vertices: seq[Vertex2D]
  var indices: seq[uint32]
  for iy in 0 .. rows:
    let frac = float32(iy) / float32(rows)
    let ink = setAlpha(hslToSrgb(Hsl(h: (1 - frac) * 360'f32, s: 1'f32,
                                      l: 0.5'f32)), alpha)
    let y = strip.y + frac * strip.h
    vertices.add Vertex2D(position: vec2(strip.x, y), color: ink)
    vertices.add Vertex2D(position: vec2(strip.x + strip.w, y), color: ink)
    if iy < rows:
      let b = uint32(vertices.len - 2)
      indices.add b
      indices.add b + 1
      indices.add b + 2
      indices.add b + 1
      indices.add b + 3
      indices.add b + 2
  artist.drawMesh(vertices, indices)
  artist.strokeRect(strip, theme.border, 1)
  var h = hue mod 360'f32
  if h < 0'f32:
    h += 360'f32
  let markerY = bounds.y + (1 - h / 360'f32) * bounds.h
  let ink = theme.text
  artist.fillTriangle(vec2(bounds.x, markerY - 5'f32),
                      vec2(bounds.x, markerY + 5'f32),
                      vec2(bounds.x + 6, markerY), ink)
  artist.fillTriangle(vec2(bounds.x + bounds.w, markerY - 5'f32),
                      vec2(bounds.x + bounds.w, markerY + 5'f32),
                      vec2(bounds.x + bounds.w - 6, markerY), ink)

widget ColorPicker(key: string, value: var Color,
                   palette: var Palette, pickerWidth = 320'f32,
                   squareSize = 0'f32, squareHeight = 0'f32,
                   paletteColumns = 8, swatchSize = 22'f32,
                   showAlpha = true, showChroma = true,
                   showNumbers = true, showPalette = true) -> WidgetNode {.category = "input", Region.}:
  ## edits value in place, emits ColorChanged. squareSize 0 = derived
  ## from pickerWidth (capped at 200); squareHeight is an old alias.
  ## showChroma deprecated/ignored — no chroma control any more.
  emits ColorChanged
  discard showChroma
  value = sanitizeColor(value)
  let original = value
  let derived = srgbToHsl(value)
  let huesId = widgetId(key)
  var hueDeg = derived.h.float64
  if derived.s <= achromaticSat:
    hueDeg = pickerHues.getOrDefault(huesId, hueDeg).float64
  var satPct = derived.s.float64 * 100
  var lumPct = derived.l.float64 * 100
  var alpha255 = value.a.float64 * 255
  var redF = round(value.r.float64 * 255)
  var greenF = round(value.g.float64 * 255)
  var blueF = round(value.b.float64 * 255)
  let hueBefore = hueDeg
  let satBefore = satPct
  let lumBefore = lumPct
  let alphaBefore = alpha255
  let redBefore = redF
  let greenBefore = greenF
  let blueBefore = blueF
  let theme = theme

  # narrow: Hue/Sat/Lum go underneath instead, so the square keeps its size
  let stripW = 24'f32
  let derivedSquare = clamp(pickerWidth - 148'f32, 96'f32, 200'f32)
  let sqSize = if squareSize > 0'f32: squareSize
               elif squareHeight > 0'f32: squareHeight
               else: derivedSquare
  let rightW = max(40'f32, pickerWidth - sqSize - stripW - 12'f32)
  let stackedHsl = rightW >= 100'f32 and sqSize >= 140'f32
  let previewH = if stackedHsl and showNumbers:
                     clamp(sqSize - 126'f32, 30'f32, 56'f32)
                   else: sqSize
  let squareId = childId(key, "square")
  let squareBounds = widgetBounds(squareId)
  # pressIn even before first layout: registers the PressBox wake,
  # else the field stays dead until other input reruns it (see Slider)
  noteCursor(squareId, ckCrosshair)
  let squarePress = pressIn(squareId)
  let squareHeld = if squarePress.isNone: capturing(squareId) else: none(Vec2)
  if squareBounds.isSome and (squarePress.isSome or squareHeld.isSome):
    let sb = squareBounds.get
    template applyPoint(point: Vec2): untyped =
      if sb.w > 0 and sb.h > 0:
        satPct = clamp01((point.x - sb.x) / sb.w).float64 * 100
        lumPct = (1 - clamp01((point.y - sb.y) / sb.h).float64) * 100
    if squarePress.isSome:
      pointerUsed = true
      capture(squareId, ckCrosshair)
      applyPoint(squarePress.get)
    else:
      applyPoint(squareHeld.get)
  tooltip(squareId,
             "Saturation (across) by luminance (up). Drag to mix the color.")

  let stripId = childId(key, "hue-strip")
  let stripBounds = widgetBounds(stripId)
  noteCursor(stripId, ckNsResize)
  let stripPress = pressIn(stripId)
  let stripHeld = if stripPress.isNone: capturing(stripId) else: none(Vec2)
  if stripBounds.isSome and (stripPress.isSome or stripHeld.isSome):
    let sb = stripBounds.get
    template applyStrip(point: Vec2): untyped =
      if sb.h > 0:
        hueDeg = (1 - clamp01((point.y - sb.y) / sb.h).float64) * 360
    if stripPress.isSome:
      pointerUsed = true
      capture(stripId, ckNsResize)
      applyStrip(stripPress.get)
    else:
      applyStrip(stripHeld.get)
  tooltip(stripId, "Hue. Drag the rainbow strip.")

  var swatchPicked: Option[Color]
  var swatchAssign = -1
  var hoveredSwatch = -1
  var paletteRows: seq[WidgetNode]
  if showPalette and palette.colors.len > 0:
    let cols = max(1, paletteColumns)
    var rowCells: seq[WidgetNode]
    for i, ink in palette.colors:
      let swatchId = childId(key, "swatch-" & $i)
      if hovered(swatchId):
        hoveredSwatch = i
      let snapped = quantize8(ink)
      # translucent current color still matches its opaque palette twin
      let selected = snapped.r == original.r and snapped.g == original.g and
        snapped.b == original.b and
        (snapped.a == original.a or snapped.a == 1'f32)
      let cell = currentUi().gui.build:
        box(swatchId, id = swatchId, width = px(swatchSize),
            height = px(swatchSize), shrink = 0):
          fill(theme.border, 3'f32)
          PaintRect(fill: snapped,
                    area: localArea(rect(2'f32, 2'f32, swatchSize - 4, swatchSize - 4)))
          if selected:
            OutlineRoundedRect(roundedStroke: theme.accent, cornerRadius: 3'f32,
                               area: insetArea(0.5'f32, 0.5'f32, 0.5'f32, 0.5'f32))
      rowCells.add cell
      let swatchTip = snapped
      let swatchName = pico8ColorName(snapped)
      tooltipBody(swatchId, proc(): WidgetNode {.closure.} =
        column([tooltipRows(currentUi(), [("Hex", formatHex(swatchTip)),
                               ("Name", if swatchName.len > 0: swatchName else: "-")]),
                Label("Click to pick - Alt+click to store here",
                      size = 13, height = 21, muted = true)], gap = 4'px))
      if clicked(swatchId):
        if keyHeld(LAlt) or keyHeld(RAlt):
          swatchAssign = i
        else:
          swatchPicked = some(snapped)
      if rowCells.len == cols or i == palette.colors.high:
        paletteRows.add row(rowCells, gap = 3'px)
        rowCells = @[]
  var addClicked, resetClicked = false
  let addButton = Button(childId(key, "add"), "Add color", height = 28'px):
    event Pressed:
      addClicked = true
  tooltip(childId(key, "add"), "Append the current color to the palette.")
  let resetButton = Button(childId(key, "reset"), "Reset", height = 28'px):
    event Pressed:
      resetClicked = true
  tooltip(childId(key, "reset"),
             "Restore the built-in PICO-8 palette (16 colors).")

  var alphaRow: WidgetNode
  if showAlpha:
    let rgbNow = color(value.r, value.g, value.b, 1)
    # Label lays out at textWidth + 20 (see label.nim), so budget
    # exactly that plus gaps (16) and the number field (56), minus
    # slack: a fixed allowance under-budgets wide loaded fonts and
    # the number field spills out of pickerWidth
    let alphaSliderW = max(48'f32,
      pickerWidth - currentUi().font.textWidth("Alpha", 13'f32) - 96'f32)
    alphaRow = sliderNumberRow(currentUi(),  key & "/alpha", "Alpha",
                               childId(key, "alpha-slider"),
                               childId(key, "alpha-num"), alpha255,
                               0.0, 255.0, 1.0,
                               @[setAlpha(rgbNow, 0), setAlpha(rgbNow, 1)],
                               tip = "Alpha: 0 transparent, 255 opaque. " &
                                 "Drag, type a number, or use the wheel.",
                               sliderWidth = alphaSliderW)

  var hslStacked: seq[WidgetNode]
  var hslFlatRow: WidgetNode
  if showNumbers:
    if stackedHsl:
      hslStacked.add numberRow(currentUi(),  key & "/hue", "Hue",
                               childId(key, "hue-num"), hueDeg, 0.0, 360.0,
                               numberFieldWidth(currentUi().font, "Hue", rightW),
                               tip = "Hue in degrees (0-360).")
      hslStacked.add numberRow(currentUi(),  key & "/sat", "Sat",
                               childId(key, "sat-num"), satPct, 0.0, 100.0,
                               numberFieldWidth(currentUi().font, "Sat", rightW),
                               tip = "Saturation percent: 0 is grey, 100 vivid.")
      hslStacked.add numberRow(currentUi(),  key & "/lum", "Lum",
                               childId(key, "lum-num"), lumPct, 0.0, 100.0,
                               numberFieldWidth(currentUi().font, "Lum", rightW),
                               tip = "Luminance percent: 0 black, 100 white.")
    else:
      hslFlatRow = row([
        numberCell(currentUi(),  key & "/hue", "Hue", childId(key, "hue-num"),
                   hueDeg, 0.0, 360.0, tip = "Hue in degrees (0-360)."),
        numberCell(currentUi(),  key & "/sat", "Sat", childId(key, "sat-num"),
                   satPct, 0.0, 100.0,
                   tip = "Saturation percent: 0 is grey, 100 vivid."),
        numberCell(currentUi(),  key & "/lum", "Lum", childId(key, "lum-num"),
                   lumPct, 0.0, 100.0,
                   tip = "Luminance percent: 0 black, 100 white.")], gap = 10'px)

  var rgbHexRow: WidgetNode
  var hexResult: tuple[ok: bool, value: Color, hasAlpha: bool] =
    (false, color(0, 0, 0, 0), false)
  if showNumbers:
    # narrow pickers wrap Hex under the RGB row (like stackedHsl)
    # instead of overflowing pickerWidth; fields also shrink a touch
    let rgbFieldW = min(54'f32, max(36'f32, (pickerWidth - 20'f32) / 3))
    let hexFieldW = min(104'f32, max(72'f32, pickerWidth - 30'f32))
    let redField = NumberField(childId(key, "red"), key & "/red", redF,
                               1.0, 0.0, 255.0, decimals = 0,
                               width = rgbFieldW, stepper = false)
    let greenField = NumberField(childId(key, "green"), key & "/green",
                                 greenF, 1.0, 0.0, 255.0, decimals = 0,
                                 width = rgbFieldW, stepper = false)
    let blueField = NumberField(childId(key, "blue"), key & "/blue", blueF,
                                1.0, 0.0, 255.0, decimals = 0,
                                width = rgbFieldW, stepper = false)
    let hexId = childId(key, "hex")
    let hexText = if value.a < 0.999'f32: formatHexAlpha(value) else: formatHex(value)
    var hexStored = numberValues.getOrDefault(hexId, hexText)
    if not focused(hexId) or gainedFocus(hexId):
      hexStored = hexText
    let hexBefore = hexStored
    let hexField = TextField(hexId, hexStored, "#RRGGBB", width = hexFieldW)
    tooltip(childId(key, "red"), "Red channel (0-255).")
    tooltip(childId(key, "green"), "Green channel (0-255).")
    tooltip(childId(key, "blue"), "Blue channel (0-255).")
    tooltip(hexId, "Hex color: #RRGGBB, plus AA alpha when translucent.")
    numberValues[hexId] = hexStored
    if hexStored != hexBefore:
      hexResult = parseHexColor(hexStored)
    var rgbColumns: seq[WidgetNode] = @[
      column([Label( "R", size = 13, muted = true, height = 22), redField], gap = 2'px),
      column([Label( "G", size = 13, muted = true, height = 22), greenField], gap = 2'px),
      column([Label( "B", size = 13, muted = true, height = 22), blueField], gap = 2'px)]
    let hexColumn = column(
      [Label( "Hex", size = 13, muted = true, height = 22), hexField], gap = 2'px)
    if pickerWidth >= 296'f32:
      rgbHexRow = row(rgbColumns & hexColumn, gap = 10'px)
    else:
      rgbHexRow = column([row(rgbColumns, gap = 10'px), hexColumn],
                         gap = 6'px)

  var candidate = original
  var hexHasAlpha = false
  var hueFromHslEdit = false
  if swatchPicked.isSome:
    candidate = swatchPicked.get
  elif hexResult.ok:
    candidate = quantize8(hexResult.value)
    hexHasAlpha = hexResult.hasAlpha
    if not hexHasAlpha:
      candidate.a = original.a
  elif redF != redBefore or greenF != greenBefore or blueF != blueBefore:
    candidate = quantize8(color(redF.float32 / 255, greenF.float32 / 255,
                                blueF.float32 / 255, alpha255.float32 / 255))
  elif hueDeg != hueBefore or satPct != satBefore or lumPct != lumBefore:
    hueFromHslEdit = true
    candidate = hslToColor(Hsl(h: hueDeg.float32, s: satPct.float32 / 100,
                               l: lumPct.float32 / 100),
                           alpha255.float32 / 255)
  if alpha255 != alphaBefore and not hexHasAlpha and swatchPicked.isNone:
    candidate = quantize8(setAlpha(candidate, alpha255.float32 / 255))
  if swatchAssign >= 0 and swatchAssign < palette.colors.len:
    palette.colors[swatchAssign] = candidate
  if addClicked:
    discard palette.addColor(candidate)
  if resetClicked:
    palette = pico8Palette()
  if candidate != original:
    value = candidate
    emit ColorChanged(id: huesId, value: value)
  let finalHsl = srgbToHsl(value)
  let chromatic = finalHsl.s > achromaticSat and finalHsl.l > 0.001'f32 and
                  finalHsl.l < 0.999'f32
  if chromatic:
    pickerHues[huesId] = finalHsl.h
  elif hueFromHslEdit:
    # hue on grey/black/white is noise — remember the dragged hue so
    # the strip doesn't snap back before saturation actually appears
    var h = hueDeg.float32 mod 360'f32
    if h < 0'f32:
      h += 360'f32
    pickerHues[huesId] = h

  let shown = if hoveredSwatch >= 0 and hoveredSwatch < palette.colors.len:
                quantize8(palette.colors[hoveredSwatch])
              else:
                value
  var statusText = formatHex(shown)
  if shown.a < 0.999'f32:
    statusText = formatHexAlpha(shown)
  let shownName = pico8ColorName(shown)
  if shownName.len > 0:
    statusText &= " - " & shownName
  let shownSnapshot = shown
  let themeSnapshot = theme
  let previewId = childId(key, "preview")
  let previewCommand = CustomDraw(
    signature: hash((int(shownSnapshot.r * 255), int(shownSnapshot.g * 255),
      int(shownSnapshot.b * 255), int(shownSnapshot.a * 255),
      themeSnapshot.field.r, themeSnapshot.border.r)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.paintCheckerboard(bounds, themeSnapshot.field, themeSnapshot.border)
      artist.fillRect(rect(bounds.x + 2, bounds.y + 2,
                           bounds.w - 4, bounds.h - 4), shownSnapshot)
      artist.strokeRect(bounds, themeSnapshot.border, 1))
  let preview = currentUi().gui.build:
    box(previewId, id = previewId, width = px(rightW),
        height = px(previewH), shrink = 0):
      previewCommand

  let paintHue = if chromatic: finalHsl.h
                 else: pickerHues.getOrDefault(huesId, finalHsl.h)
  let paintSat = finalHsl.s
  let paintLum = finalHsl.l
  let paintAlpha = value.a
  let squareCommand = CustomDraw(
    signature: hash((int(paintHue * 10), int(paintSat * 1000),
      int(paintLum * 1000), int(paintAlpha * 255),
      themeSnapshot.field.r, themeSnapshot.border.r)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.colorSquarePaint(bounds, paintHue, paintSat, paintLum,
                              paintAlpha, themeSnapshot))
  let square = currentUi().gui.build:
    box(squareId, id = squareId, width = px(sqSize),
        height = px(sqSize), shrink = 0):
      squareCommand

  let stripCommand = CustomDraw(
    signature: hash((int(paintHue * 10), int(paintAlpha * 255),
      themeSnapshot.field.r, themeSnapshot.border.r)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.hueStripPaint(bounds, paintHue, paintAlpha, themeSnapshot))
  let hueStrip = currentUi().gui.build:
    box(stripId, id = stripId, width = px(stripW),
        height = px(sqSize), shrink = 0):
      stripCommand

  var rightItems: seq[WidgetNode] = @[preview]
  for node in hslStacked:
    rightItems.add node
  let band1 = row([row([square, hueStrip], gap = 4'px),
                   column(rightItems, gap = 6'px, width = px(rightW))],
                  gap = 8'px, align = AlignStart)

  let paletteLabel = if palette.name.len > 0: palette.name else: "Custom colors"
  var items: seq[WidgetNode]
  items.add band1
  items.add Label( statusText, size = 13, muted = true, height = 22)
  if showNumbers and not stackedHsl:
    items.add hslFlatRow
  if showPalette:
    items.add Label( paletteLabel, size = 13, muted = true, height = 22)
    for paletteRow in paletteRows:
      items.add paletteRow
    items.add row([addButton, resetButton], gap = 6'px)
  if showNumbers: items.add rgbHexRow
  if showAlpha: items.add alphaRow
  column(items, gap = 8'px, width = px(pickerWidth))