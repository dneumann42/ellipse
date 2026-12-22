## Headless checks for the palette module, the Oklch color math, the
## Slider widget and the ColorPicker (pointer/keyboard simulation over
## resolved layout bounds, like testGallery but without a GPU).

import std/[math, options, os, strutils, unittest]
import ellipse/ui/widgets

const view = rect(0, 0, 900, 720)
const pickerKey = "test/picker"

type Harness = object
  ui: WidgetUi
  ink: Color
  palette: Palette
  volume: float
  quantity: float
  pointer: Vec2
  pickerW: float32
  squareSz: float32
  hidePalette: bool

proc frame(h: var Harness; input: WidgetInput) =
  h.ui.beginWidgets(view, view, input)
  let tree = h.ui.build:
    column(gap = 10'px):
      ColorPicker(pickerKey, h.ink, h.palette,
                  pickerWidth = h.pickerW, squareSize = h.squareSz,
                  showPalette = not h.hidePalette)
      Slider(widgetId("test/volume"), "test/volume", h.volume,
             0.0, 1.0, 0.01)
      NumberField(widgetId("test/num"), "test/num", h.quantity,
                  1.0, 0.0, 100.0, decimals = 0)
  h.ui.gui.resolveOnly(tree)

proc idle(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc settle(h: var Harness) =
  h.pointer = vec2(-1, -1)
  for _ in 0 ..< 3:
    h.idle()

proc center(h: Harness; key: string): Vec2 =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get.xy + bounds.get.wh * 0.5'f32

proc boundsOf(h: Harness; key: string): Rect =
  let bounds = h.ui.gui.widgetBounds(widgetId(key))
  doAssert bounds.isSome, "no bounds for " & key
  bounds.get

proc click(h: var Harness; key: string) =
  let point = h.center(key)
  h.pointer = point
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))
  h.frame(WidgetInput(pointer: point))

proc pressAt(h: var Harness; point: Vec2) =
  h.pointer = point
  h.frame(WidgetInput(pointer: point, pressed: some(point), held: true))

proc dragTo(h: var Harness; point: Vec2) =
  h.pointer = point
  h.frame(WidgetInput(pointer: point, held: true))

proc release(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc keys(h: var Harness; strokes: seq[KeyEvent]) =
  h.frame(WidgetInput(pointer: h.pointer, keys: strokes))

proc typeText(h: var Harness; text: string) =
  h.keys(@[KeyEvent(kind: Text, text: text)])

proc clearField(h: var Harness) =
  var strokes: seq[KeyEvent]
  for _ in 0 ..< 16:
    strokes.add KeyEvent(kind: Backspace)
  h.keys(strokes)

proc start(ink: Color; pickerW = 320'f32, squareSz = 0'f32;
           hidePalette = false): Harness =
  result.ui = newWidgetUi()
  result.ink = ink
  result.palette = pico8Palette()
  result.volume = 0.5
  result.quantity = 10
  result.pointer = vec2(-1, -1)
  result.pickerW = pickerW
  result.squareSz = squareSz
  result.hidePalette = hidePalette
  result.idle()

proc startSized(ink: Color; pickerW, squareSz: float32): Harness =
  start(ink, pickerW, squareSz)

func hueDiff(a, b: float32): float32 =
  var d = abs(a - b) mod 360'f32
  if d > 180: d = 360 - d
  d

suite "palette module":
  test "the PICO-8 palette is verbatim and round-trips through chroma":
    let expected = ["#000000", "#1D2B53", "#7E2553", "#008751",
                    "#AB5236", "#5F574F", "#C2C3C7", "#FFF1E8",
                    "#FF004D", "#FFA300", "#FFEC27", "#00E436",
                    "#29ADFF", "#83769C", "#FF77A8", "#FFCCAA"]
    let colors = pico8Colors()
    check pico8Palette().name == "PICO-8"
    check pico8Palette().colors.len == 16
    for i, hex in expected:
      check pico8Hex[i] == hex
      check colors[i].toHtmlHex == hex
      check formatHex(colors[i]) == hex
      check quantize8(colors[i]) == colors[i]
      check pico8ColorName(colors[i]) == pico8Names[i]

  test "palette files save and load exactly, alpha included":
    var palette = pico8Palette()
    check palette.addColor(color(0.07'f32, 0.2, 0.34, 0.5))
    check not palette.addColor(pico8Colors()[2])
    let path = getTempDir() / ("ellipse-palette-" & $getCurrentProcessId() & ".txt")
    defer: removeFile(path)
    check savePaletteToFile(palette, path) == path
    let (ok, loaded, error) = tryLoadPalette(path)
    check ok
    check error == ""
    check loaded.name == "PICO-8"
    check loaded.colors.len == palette.colors.len
    for i, ink in palette.colors:
      check loaded.colors[i] == quantize8(ink)
    let (missingOk, _, missingError) = tryLoadPalette(path & ".gone")
    check not missingOk
    check missingError.len > 0

  test "palette text parsing skips comments and reports bad lines":
    let (palette, errors) = parsePaletteText(
      "; a comment\nname: Mine\n#FF0000\n# a hash comment\n\n00ff0080\nnope\n")
    check palette.name == "Mine"
    check palette.colors.len == 2
    check palette.colors[0] == color(1, 0, 0)
    check palette.colors[1].a == quantizeChannel(128'f32 / 255)
    check errors.len == 1
    check errors[0].startsWith("line 7")

  test "gpl text parses names, duplicates and reports bad lines":
    let (palette, errors) = parseGplPalette(
      "GIMP Palette\nName: Gothivania 128\nColumns: 16\n#\n" &
      "0 0 0 Transparent\n0 0 0 Black\n24 24 24 Gray 02\n255 0 0 Pure Red\n")
    check errors.len == 0
    check palette.name == "Gothivania 128"
    check palette.colors.len == 4
    check palette.colors[0] == color(0, 0, 0)
    check palette.colors[1] == color(0, 0, 0)
    check palette.colors[2] == color(24'f32 / 255, 24'f32 / 255, 24'f32 / 255)
    check palette.colors[3] == color(1, 0, 0)
    check palette.names == @["Transparent", "Black", "Gray 02", "Pure Red"]
    check paletteColorName(palette, color(1, 0, 0)) == "Pure Red"
    check paletteColorName(palette, color(0, 1, 0)) == ""

    let (messy, messyErrors) = parseGplPalette(
      "10 20 30 No Header Ok\n256 0 0 Too Big\n1 2 short\nx y z Broken\n5 5 5\n")
    check messy.colors.len == 2
    check messy.names == @["No Header Ok", ""]
    check messyErrors.len == 3
    check messyErrors[0].startsWith("line 2")
    check messyErrors[2].startsWith("line 4")

  test "gpl palettes round-trip and load from files":
    var palette = pico8Palette()
    check palette.addColor(color(0.07'f32, 0.2, 0.34))
    let path = getTempDir() / ("ellipse-palette-" & $getCurrentProcessId() & ".gpl")
    defer: removeFile(path)
    writeFile(path, formatGplPalette(palette))
    let (ok, loaded, error) = tryLoadGplPalette(path)
    check ok
    check error == ""
    check loaded.name == "PICO-8"
    check loaded.colors.len == palette.colors.len
    for i, ink in palette.colors:
      check loaded.colors[i] == quantize8(ink)
      check loaded.names[i] == palette.names[i]
    let (missingOk, _, missingError) = tryLoadGplPalette(path & ".gone")
    check not missingOk
    check missingError.len > 0
    let emptyPath = path & ".empty"
    writeFile(emptyPath, "GIMP Palette\nName: Empty\n#\n")
    defer: removeFile(emptyPath)
    let (emptyOk, _, emptyError) = tryLoadGplPalette(emptyPath)
    check not emptyOk
    check emptyError.startsWith("no colors found")

suite "color math":
  test "oklch conversion stays in gamut and preserves hue":
    for hDeg in [0'f32, 30, 60, 90, 120, 150, 180, 210, 240, 270, 300, 330]:
      for L in [0.2'f32, 0.5, 0.8]:
        let vivid = oklchToSrgb(Oklch(l: L, c: 0.35'f32, h: hDeg))
        check vivid.inGamut
        check vivid.a == 1'f32
      let mid = oklchToColor(Oklch(l: 0.6'f32, c: 0.1'f32, h: hDeg), 0.75'f32)
      check mid.a == quantizeChannel(0.75'f32)
      check hueDiff(srgbToOklch(mid).h, hDeg) < 2'f32

  test "achromatic colors are neutral and luminance keeps alpha":
    let grey = oklchToColor(Oklch(l: 0.5'f32, c: 0, h: 123'f32), 0.5'f32)
    check grey.r == grey.g and grey.g == grey.b
    check grey.a == quantizeChannel(0.5'f32)
    let red = color(1, 0, 0, 0.4)
    let lighter = withLuminance(red, 0.75'f32)
    check lighter.a == quantizeChannel(0.4'f32)
    check srgbToOklch(lighter).l > srgbToOklch(red).l
    check hueDiff(srgbToOklch(lighter).h, srgbToOklch(red).h) < 3'f32
    check relativeLuminance(color(1, 1, 1)) == 1'f32
    check relativeLuminance(color(0, 0, 0)) == 0'f32

  test "hex parsing is strict about shape but never crashes":
    check parseHexColor("#f00") == (true, color(1, 0, 0), false)
    check parseHexColor("FF77A8").value == pico8Colors()[14]
    let withAlpha = parseHexColor("#FF77A880")
    check withAlpha.ok and withAlpha.hasAlpha
    check withAlpha.value.a == quantizeChannel(128'f32 / 255)
    check not parseHexColor("#XYZXYZ").ok
    check not parseHexColor("#12345").ok
    check not parseHexColor("").ok
    check not parseHexColor("#GGHHII").ok
    for ink in pico8Colors():
      check parseHexColor(formatHex(ink)).value == ink

  test "an oklab round trip lands within one 8-bit step":
    for ink in pico8Colors():
      let back = quantize8(setAlpha(ink.polarOklab.color, ink.a))
      check abs(back.r - ink.r) <= 1'f32 / 255
      check abs(back.g - ink.g) <= 1'f32 / 255
      check abs(back.b - ink.b) <= 1'f32 / 255

  test "hsl round trip lands within one 8-bit step, primaries exact":
    check srgbToHsl(color(1, 0, 0)) == Hsl(h: 0'f32, s: 1'f32, l: 0.5'f32)
    check srgbToHsl(color(0, 1, 0)) == Hsl(h: 120'f32, s: 1'f32, l: 0.5'f32)
    check srgbToHsl(color(0, 0, 1)) == Hsl(h: 240'f32, s: 1'f32, l: 0.5'f32)
    check srgbToHsl(color(0.5'f32, 0.5, 0.5)) == Hsl(h: 0'f32, s: 0'f32, l: 0.5'f32)
    check hslToSrgb(Hsl(h: 360'f32, s: 1, l: 0.5)) == color(1, 0, 0)
    check hslToSrgb(Hsl(h: -60'f32, s: 1, l: 0.5)) == color(1, 0, 1)
    for ink in pico8Colors():
      let back = quantize8(setAlpha(hslToSrgb(srgbToHsl(ink)), ink.a))
      check abs(back.r - ink.r) <= 1'f32 / 255
      check abs(back.g - ink.g) <= 1'f32 / 255
      check abs(back.b - ink.b) <= 1'f32 / 255
    # every point of the square is a real sRGB color: no gamut mapping
    for hDeg in [0'f32, 60, 120, 180, 240, 300]:
      for s in [0'f32, 0.5, 1.0]:
        for l in [0'f32, 0.5, 1.0]:
          check hslToSrgb(Hsl(h: hDeg, s: s, l: l)).inGamut

suite "slider widget":
  test "click and drag set the value, keys and wheel step it":
    var h = start(pico8Colors()[2])
    let sliderBounds = h.boundsOf("test/volume")
    let threeQuarters = vec2(sliderBounds.x + sliderBounds.w * 0.75'f32,
                             sliderBounds.y + sliderBounds.h / 2)
    h.pressAt(threeQuarters)
    check abs(h.volume - 0.75) < 0.06
    h.dragTo(vec2(sliderBounds.x + 12, sliderBounds.y + sliderBounds.h / 2))
    check h.volume < 0.1
    h.release()
    # keyboard: the press focused the slider
    h.keys(@[KeyEvent(kind: End)])
    check h.volume == 1.0
    h.keys(@[KeyEvent(kind: Home)])
    check h.volume == 0.0
    h.keys(@[KeyEvent(kind: Right)])
    check abs(h.volume - 0.01) < 0.001
    h.keys(@[KeyEvent(kind: PageUp)])
    check abs(h.volume - 0.11) < 0.01
    # wheel over the slider nudges by one step
    h.pointer = h.center("test/volume")
    h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, 1)))
    check abs(h.volume - 0.12) < 0.01

suite "number field improvements":
  test "the wheel spins and shift multiplies arrow steps":
    var h = start(pico8Colors()[2])
    h.pointer = h.center("test/num")
    h.frame(WidgetInput(pointer: h.pointer, wheel: vec2(0, 1)))
    check h.quantity == 11
    h.click("test/num")
    h.keys(@[KeyEvent(kind: Up, shift: true)])
    check h.quantity == 21
    h.keys(@[KeyEvent(kind: Down)])
    check h.quantity == 20

suite "color picker":
  test "clicking a palette swatch picks its exact color":
    var h = start(pico8Colors()[2])
    h.click(childId(pickerKey, "swatch-11").widgetIdLabel)
    check h.ink == pico8Colors()[11]

  test "showPalette=false hides the swatch section":
    var h = start(pico8Colors()[11], hidePalette = true)
    check h.ui.gui.widgetBounds(childId(pickerKey, "swatch-0")).isNone
    check h.ui.gui.widgetBounds(childId(pickerKey, "add")).isNone
    check h.ui.gui.widgetBounds(childId(pickerKey, "reset")).isNone
    check h.ui.gui.widgetBounds(childId(pickerKey, "square")).isSome

  test "the field is square; dragging it sets saturation/luminance, keeps hue":
    var h = start(pico8Colors()[12])
    let hueBefore = srgbToHsl(h.ink).h
    let field = h.boundsOf(childId(pickerKey, "square").widgetIdLabel)
    check abs(field.w - field.h) < 0.01'f32
    # the stacked Hue/Sat/Lum column stays inside the picker width
    let hueNum = h.boundsOf(childId(pickerKey, "hue-num").widgetIdLabel)
    check hueNum.x + hueNum.w <= field.x + 320'f32 + 0.01'f32
    let nearTop = vec2(field.x + field.w * 0.4'f32, field.y + 8)
    h.pressAt(nearTop)
    h.settle()
    check srgbToHsl(h.ink).l > 0.8'f32
    check abs(srgbToHsl(h.ink).s - 0.4'f32) < 0.06'f32
    check hueDiff(srgbToHsl(h.ink).h, hueBefore) < 4'f32
    h.release()

  test "dragging the hue strip changes hue but keeps saturation/luminance":
    var h = start(pico8Colors()[8])
    let before = srgbToHsl(h.ink)
    let strip = h.boundsOf(childId(pickerKey, "hue-strip").widgetIdLabel)
    let field = h.boundsOf(childId(pickerKey, "square").widgetIdLabel)
    check abs(strip.h - field.h) < 0.01'f32
    # three quarters down the strip is hue 90 (360 at the top, 0 at the bottom)
    h.pressAt(vec2(strip.x + strip.w / 2, strip.y + strip.h * 0.75'f32))
    h.settle()
    let after = srgbToHsl(h.ink)
    check hueDiff(after.h, 90'f32) < 6'f32
    check abs(after.s - before.s) < 0.04'f32
    check abs(after.l - before.l) < 0.04'f32
    h.release()

  test "a narrow picker keeps its square and a flat Hue/Sat/Lum row":
    var h = startSized(pico8Colors()[8], 244'f32, 120'f32)
    let field = h.boundsOf(childId(pickerKey, "square").widgetIdLabel)
    check abs(field.w - field.h) < 0.01'f32
    check abs(field.w - 120'f32) < 0.01'f32
    # flat-row Hue field exists and edits hue
    discard h.boundsOf(childId(pickerKey, "hue-num").widgetIdLabel)
    h.click(childId(pickerKey, "hue-num").widgetIdLabel)
    h.clearField()
    h.typeText("200")
    h.settle()
    check hueDiff(srgbToHsl(h.ink).h, 200'f32) < 3'f32

  test "typing Hue, Sat and Lum sets the HSL color":
    var h = start(pico8Colors()[8])
    h.click(childId(pickerKey, "hue-num").widgetIdLabel)
    h.clearField()
    h.typeText("120")
    h.settle()
    check hueDiff(srgbToHsl(h.ink).h, 120'f32) < 2'f32
    h.click(childId(pickerKey, "sat-num").widgetIdLabel)
    h.clearField()
    h.typeText("50")
    h.settle()
    check abs(srgbToHsl(h.ink).s - 0.5'f32) < 0.02'f32
    h.click(childId(pickerKey, "lum-num").widgetIdLabel)
    h.clearField()
    h.typeText("25")
    h.settle()
    check abs(srgbToHsl(h.ink).l - 0.25'f32) < 0.02'f32
    check hueDiff(srgbToHsl(h.ink).h, 120'f32) < 3'f32

  test "the alpha slider changes alpha only":
    var h = start(pico8Colors()[8])
    let before = h.ink
    let alphaBounds = h.boundsOf(childId(pickerKey, "alpha-slider").widgetIdLabel)
    h.pressAt(vec2(alphaBounds.x + alphaBounds.w * 0.1'f32,
                   alphaBounds.y + alphaBounds.h / 2))
    h.settle()
    check h.ink.a < 0.25'f32
    check h.ink.r == before.r and h.ink.g == before.g and h.ink.b == before.b
    h.release()

  test "typing RGB and hex sets exact channels":
    var h = start(pico8Colors()[2])
    h.click(childId(pickerKey, "red").widgetIdLabel)
    h.clearField()
    h.typeText("128")
    h.settle()
    check abs(h.ink.r - 128'f32 / 255) < 0.001'f32
    h.click(childId(pickerKey, "hex").widgetIdLabel)
    h.clearField()
    h.typeText("FF77A8")
    h.settle()
    let pink = pico8Colors()[14]
    check h.ink.r == pink.r and h.ink.g == pink.g and h.ink.b == pink.b

  test "add-to-palette appends once and reset restores PICO-8":
    var h = start(parseHtmlHex("#123456"))
    h.idle()
    h.click(childId(pickerKey, "add").widgetIdLabel)
    check h.palette.colors.len == 17
    check h.palette.colors[^1] == parseHtmlHex("#123456")
    h.click(childId(pickerKey, "add").widgetIdLabel)
    check h.palette.colors.len == 17
    h.click(childId(pickerKey, "reset").widgetIdLabel)
    check h.palette.colors.len == 16
    check h.palette.name == "PICO-8"
