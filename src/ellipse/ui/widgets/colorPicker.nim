## A Win98 Paint-style color picker ("Edit Colors" dialog layout):
## a square saturation-by-luminance field at the current hue, a
## vertical rainbow hue strip beside it, a preview box, Hue/Sat/Lum
## and Red/Green/Blue number fields, a hex field, and a palette of
## custom-color swatches. No hue/chroma/luminance sliders: hue comes
## from the strip (or the Hue field), saturation and luminance from
## dragging in the square (or the Sat/Lum fields).
##
## The working space is HSL (see colorMath): the square's axes are
## saturation (x) and luminance (y) at the picked hue, and every
## point of the square is a valid sRGB color, so there is no gamut
## mapping and no hue shift while dragging. Every value written back
## is snapped to the 8-bit sRGB grid, so hex, RGB and palette
## comparisons are exact. Alpha is carried through every conversion
## and shown over a checkerboard in the preview, field, hue strip
## and alpha slider; alpha is the one slider kept (Win98 had none),
## gated by showAlpha. showNumbers gates all the number fields
## (Hue/Sat/Lum, RGB and hex); the square and strip stay draggable.
##
## Palette editing: click a swatch to pick it, Alt+click a swatch to
## store the current color in that slot, "Add color" appends the
## current color, "Reset" restores the PICO-8 palette. Saving the
## palette to a file is the caller's job (savePaletteToFile in
## palette.nim); the gallery and Nomicon wire buttons to it.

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
                     stops: seq[Color]; tip = ""): WidgetNode =
  let slider = Slider(sliderId, ui, key & "/slider", value, minimum,
                      maximum, step, stops = stops).withSizing(grow = 1)
  let number = NumberField(numberId, ui, key & "/number", value, step,
                           minimum, maximum, decimals = 0,
                           width = 56'f32, stepper = false)
  if tip.len > 0:
    ui.tooltip(sliderId, tip)
    ui.tooltip(numberId, tip)
  row([Label(ui, text, size = 13, muted = true, height = 32).withSizing(shrink = 0),
       slider, number.withSizing(shrink = 0)],
      gap = 8'px, align = AlignCenter)

proc numberFieldWidth(font: WidgetFont; label: string; avail: float32): float32 =
  ## Width for a number field beside its label inside `avail` px:
  ## what is left after the label (text plus Label's padding) and gap.
  let labelW = font.textWidth(label, 13'f32) + 20'f32
  clamp(avail - labelW - 6'f32, 36'f32, 64'f32)

proc numberRow(ui: var WidgetUi; key: string; label: string; id: WidgetId;
               value: var float; minimum, maximum: float;
               fieldW: float32; tip = ""): WidgetNode =
  ## A label-plus-number-field row sized to fit a column of the
  ## given width: the field takes what is left of it.
  let number = NumberField(id, ui, key, value, 1.0, minimum, maximum,
                           decimals = 0, width = fieldW, stepper = false)
  if tip.len > 0:
    ui.tooltip(id, tip)
  row([Label(ui, label, size = 13, muted = true, height = 32).withSizing(shrink = 0),
       number.withSizing(shrink = 0)], gap = 6'px, align = AlignCenter)

proc numberCell(ui: var WidgetUi; key: string; label: string; id: WidgetId;
                value: var float; minimum, maximum: float;
                tip = ""): WidgetNode =
  ## A label-above-number-field cell (the narrow-width Hue/Sat/Lum row).
  let number = NumberField(id, ui, key, value, 1.0, minimum, maximum,
                           decimals = 0, width = 54'f32, stepper = false)
  if tip.len > 0:
    ui.tooltip(id, tip)
  column([Label(ui, label, size = 13, muted = true, height = 22), number],
         gap = 2'px)

proc colorSquarePaint(artist: Artist2D; bounds: Rect; hue, sat, lum, alpha: float32;
                      theme: WidgetTheme) =
  ## The square saturation (x) by luminance (y) field at `hue`, as a
  ## vertex-color mesh over a checkerboard (visible when alpha < 1),
  ## with a ring marker showing the picked color. Top edge is white,
  ## bottom edge black, left edge the grey ramp, right edge fully
  ## saturated -- the Win98 field.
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
  ## The vertical rainbow strip: hue runs top (red, 360) to bottom
  ## (red, 0) at full saturation and mid luminance. Two triangular
  ## pointers in the margins flank the picked hue, Win98 style.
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

widget ColorPicker(ui: var WidgetUi, key: string, value: var Color,
                   palette: var Palette, pickerWidth = 320'f32,
                   squareSize = 0'f32, squareHeight = 0'f32,
                   paletteColumns = 8, swatchSize = 22'f32,
                   showAlpha = true, showChroma = true,
                   showNumbers = true) -> WidgetNode:
  ## Edit value in place; palette supplies the swatches and is
  ## edited by Alt+click / Add / Reset. Emits ColorChanged.
  ## squareSize 0 derives the square from pickerWidth (leaving a
  ## ~112px column for preview and Hue/Sat/Lum, capped at 200);
  ## squareHeight is the pre-square field height, kept only as a
  ## deprecated alias for squareSize. showChroma is deprecated and
  ## ignored: there is no chroma control any more.
  emits ColorChanged
  discard showChroma
  value = sanitizeColor(value)
  let original = value
  let derived = srgbToHsl(value)
  let huesId = widgetId(key)
  var hueDeg = derived.h.float64
  if derived.s <= achromaticSat:
    hueDeg = ui.pickerHues.getOrDefault(huesId, hueDeg).float64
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
  let theme = ui.theme

  # Layout: square + hue strip on the left, preview and (when there
  # is room) stacked Hue/Sat/Lum fields on the right -- the Win98
  # arrangement. Narrow pickers put Hue/Sat/Lum in a row underneath
  # instead, so the square keeps its size.
  let stripW = 24'f32
  let derivedSquare = clamp(pickerWidth - 148'f32, 96'f32, 200'f32)
  let sqSize = if squareSize > 0'f32: squareSize
               elif squareHeight > 0'f32: squareHeight
               else: derivedSquare
  let rightW = max(56'f32, pickerWidth - sqSize - stripW - 12'f32)
  let stackedHsl = rightW >= 100'f32 and sqSize >= 140'f32
  let previewH = if stackedHsl and showNumbers:
                     clamp(sqSize - 126'f32, 30'f32, 56'f32)
                   else: sqSize
  # -- the square field: drag sets saturation and luminance
  let squareId = childId(key, "square")
  let squareBounds = ui.gui.widgetBounds(squareId)
  # pressIn runs even before the first layout: it registers the
  # PressBox interest that wakes this region for the first press
  # (see Slider for why gating it on bounds leaves the field dead).
  let squarePress = ui.pressIn(squareId)
  let squareHeld = if squarePress.isNone: ui.capturing(squareId) else: none(Vec2)
  if squareBounds.isSome and (squarePress.isSome or squareHeld.isSome):
    let sb = squareBounds.get
    template applyPoint(point: Vec2): untyped =
      if sb.w > 0 and sb.h > 0:
        satPct = clamp01((point.x - sb.x) / sb.w).float64 * 100
        lumPct = (1 - clamp01((point.y - sb.y) / sb.h).float64) * 100
    if squarePress.isSome:
      ui.pointerUsed = true
      ui.capture(squareId)
      applyPoint(squarePress.get)
    else:
      applyPoint(squareHeld.get)
  ui.tooltip(squareId,
             "Saturation (across) by luminance (up). Drag to mix the color.")

  # -- the hue strip: drag sets hue, keeping saturation/luminance
  let stripId = childId(key, "hue-strip")
  let stripBounds = ui.gui.widgetBounds(stripId)
  let stripPress = ui.pressIn(stripId)
  let stripHeld = if stripPress.isNone: ui.capturing(stripId) else: none(Vec2)
  if stripBounds.isSome and (stripPress.isSome or stripHeld.isSome):
    let sb = stripBounds.get
    template applyStrip(point: Vec2): untyped =
      if sb.h > 0:
        hueDeg = (1 - clamp01((point.y - sb.y) / sb.h).float64) * 360
    if stripPress.isSome:
      ui.pointerUsed = true
      ui.capture(stripId)
      applyStrip(stripPress.get)
    else:
      applyStrip(stripHeld.get)
  ui.tooltip(stripId, "Hue. Drag the rainbow strip.")

  # -- palette grid: click picks, Alt+click stores the current color
  var swatchPicked: Option[Color]
  var swatchAssign = -1
  var hoveredSwatch = -1
  var paletteRows: seq[WidgetNode]
  if palette.colors.len > 0:
    let cols = max(1, paletteColumns)
    var rowCells: seq[WidgetNode]
    for i, ink in palette.colors:
      let swatchId = childId(key, "swatch-" & $i)
      if ui.hovered(swatchId):
        hoveredSwatch = i
      let snapped = quantize8(ink)
      # A translucent current color still highlights its opaque
      # palette twin; the alpha lives in the Alpha slider.
      let selected = snapped.r == original.r and snapped.g == original.g and
        snapped.b == original.b and
        (snapped.a == original.a or snapped.a == 1'f32)
      let cell = ui.gui.build:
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
      ui.tooltipBody(swatchId, proc(u: var WidgetUi): WidgetNode {.closure.} =
        column([u.tooltipRows([("Hex", formatHex(swatchTip)),
                               ("Name", if swatchName.len > 0: swatchName else: "-")]),
                Label(u, "Click to pick - Alt+click to store here",
                      size = 13, height = 21, muted = true)], gap = 4'px))
      if ui.clicked(swatchId):
        if keyHeld(LAlt) or keyHeld(RAlt):
          swatchAssign = i
        else:
          swatchPicked = some(snapped)
      if rowCells.len == cols or i == palette.colors.high:
        paletteRows.add row(rowCells, gap = 3'px)
        rowCells = @[]
  var addClicked, resetClicked = false
  let addButton = Button(childId(key, "add"), ui, "Add color", height = 28'px):
    event Pressed:
      addClicked = true
  ui.tooltip(childId(key, "add"), "Append the current color to the palette.")
  let resetButton = Button(childId(key, "reset"), ui, "Reset", height = 28'px):
    event Pressed:
      resetClicked = true
  ui.tooltip(childId(key, "reset"),
             "Restore the built-in PICO-8 palette (16 colors).")

  # -- alpha slider (the only slider left), with matching number
  var alphaRow: WidgetNode
  if showAlpha:
    let rgbNow = color(value.r, value.g, value.b, 1)
    alphaRow = sliderNumberRow(ui, key & "/alpha", "Alpha",
                               childId(key, "alpha-slider"),
                               childId(key, "alpha-num"), alpha255,
                               0.0, 255.0, 1.0,
                               @[setAlpha(rgbNow, 0), setAlpha(rgbNow, 1)],
                               tip = "Alpha: 0 transparent, 255 opaque. " &
                                 "Drag, type a number, or use the wheel.")

  # -- Hue/Sat/Lum numbers (stacked beside the field when there is
  #    room, a flat row underneath when there is not)
  var hslStacked: seq[WidgetNode]
  var hslFlatRow: WidgetNode
  if showNumbers:
    if stackedHsl:
      hslStacked.add numberRow(ui, key & "/hue", "Hue",
                               childId(key, "hue-num"), hueDeg, 0.0, 360.0,
                               numberFieldWidth(ui.font, "Hue", rightW),
                               tip = "Hue in degrees (0-360).")
      hslStacked.add numberRow(ui, key & "/sat", "Sat",
                               childId(key, "sat-num"), satPct, 0.0, 100.0,
                               numberFieldWidth(ui.font, "Sat", rightW),
                               tip = "Saturation percent: 0 is grey, 100 vivid.")
      hslStacked.add numberRow(ui, key & "/lum", "Lum",
                               childId(key, "lum-num"), lumPct, 0.0, 100.0,
                               numberFieldWidth(ui.font, "Lum", rightW),
                               tip = "Luminance percent: 0 black, 100 white.")
    else:
      hslFlatRow = row([
        numberCell(ui, key & "/hue", "Hue", childId(key, "hue-num"),
                   hueDeg, 0.0, 360.0, tip = "Hue in degrees (0-360)."),
        numberCell(ui, key & "/sat", "Sat", childId(key, "sat-num"),
                   satPct, 0.0, 100.0,
                   tip = "Saturation percent: 0 is grey, 100 vivid."),
        numberCell(ui, key & "/lum", "Lum", childId(key, "lum-num"),
                   lumPct, 0.0, 100.0,
                   tip = "Luminance percent: 0 black, 100 white.")], gap = 10'px)

  # -- RGB numbers and hex
  var rgbHexRow: WidgetNode
  var hexResult: tuple[ok: bool, value: Color, hasAlpha: bool] =
    (false, color(0, 0, 0, 0), false)
  if showNumbers:
    let redField = NumberField(childId(key, "red"), ui, key & "/red", redF,
                               1.0, 0.0, 255.0, decimals = 0,
                               width = 54'f32, stepper = false)
    let greenField = NumberField(childId(key, "green"), ui, key & "/green",
                                 greenF, 1.0, 0.0, 255.0, decimals = 0,
                                 width = 54'f32, stepper = false)
    let blueField = NumberField(childId(key, "blue"), ui, key & "/blue", blueF,
                                1.0, 0.0, 255.0, decimals = 0,
                                width = 54'f32, stepper = false)
    let hexId = childId(key, "hex")
    let hexText = if value.a < 0.999'f32: formatHexAlpha(value) else: formatHex(value)
    var hexStored = ui.numberValues.getOrDefault(hexId, hexText)
    if not focused(hexId) or gainedFocus(hexId):
      hexStored = hexText
    let hexBefore = hexStored
    let hexField = TextField(hexId, ui, hexStored, "#RRGGBB", width = 104'f32)
    ui.tooltip(childId(key, "red"), "Red channel (0-255).")
    ui.tooltip(childId(key, "green"), "Green channel (0-255).")
    ui.tooltip(childId(key, "blue"), "Blue channel (0-255).")
    ui.tooltip(hexId, "Hex color: #RRGGBB, plus AA alpha when translucent.")
    ui.numberValues[hexId] = hexStored
    if hexStored != hexBefore:
      hexResult = parseHexColor(hexStored)
    rgbHexRow = row([
      column([Label(ui, "R", size = 13, muted = true, height = 22), redField], gap = 2'px),
      column([Label(ui, "G", size = 13, muted = true, height = 22), greenField], gap = 2'px),
      column([Label(ui, "B", size = 13, muted = true, height = 22), blueField], gap = 2'px),
      column([Label(ui, "Hex", size = 13, muted = true, height = 22), hexField], gap = 2'px)],
      gap = 10'px)

  # -- resolve this frame's edits into the stored color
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
    ui.pickerHues[huesId] = finalHsl.h
  elif hueFromHslEdit:
    # Hue dragged on a grey/black/white: remember it anyway, so the
    # strip does not snap back until saturation actually appears.
    var h = hueDeg.float32 mod 360'f32
    if h < 0'f32:
      h += 360'f32
    ui.pickerHues[huesId] = h

  # -- preview + status label, painted from the settled color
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
  let themeSnapshot = ui.theme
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
  let preview = ui.gui.build:
    box(previewId, id = previewId, width = px(rightW),
        height = px(previewH), shrink = 0):
      previewCommand

  let paintHue = if chromatic: finalHsl.h
                 else: ui.pickerHues.getOrDefault(huesId, finalHsl.h)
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
  let square = ui.gui.build:
    box(squareId, id = squareId, width = px(sqSize),
        height = px(sqSize), shrink = 0):
      squareCommand

  let stripCommand = CustomDraw(
    signature: hash((int(paintHue * 10), int(paintAlpha * 255),
      themeSnapshot.field.r, themeSnapshot.border.r)),
    paint: proc(artist: Artist2D; bounds: Rect; options: DrawOptions) =
      artist.hueStripPaint(bounds, paintHue, paintAlpha, themeSnapshot))
  let hueStrip = ui.gui.build:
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
  items.add Label(ui, statusText, size = 13, muted = true, height = 22)
  if showNumbers and not stackedHsl:
    items.add hslFlatRow
  items.add Label(ui, paletteLabel, size = 13, muted = true, height = 22)
  for paletteRow in paletteRows:
    items.add paletteRow
  items.add row([addButton, resetButton], gap = 6'px)
  if showNumbers: items.add rgbHexRow
  if showAlpha: items.add alphaRow
  column(items, gap = 8'px, width = px(pickerWidth))