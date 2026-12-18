import std/[math, unittest]
import ellipse/ui/widgets/colorMath

suite "quantization":
  test "channel rounds to the grid instead of truncating":
    # 77/255 in float32 lands just under 77; truncating gives 76
    check quantizeChannel(77'f32 / 255'f32) == 77'f32 / 255'f32
    check quantizeChannel(0.5'f32) == 128'f32 / 255'f32
    check quantizeChannel(-1'f32) == 0'f32
    check quantizeChannel(2'f32) == 1'f32

  test "formatHex rounds the same way":
    check formatHex(color(77'f32 / 255, 0, 0, 1)) == "#4D0000"
    check formatHex(color(1, 1, 1, 1)) == "#FFFFFF"
    check formatHexAlpha(color(0, 0, 0, 0)) == "#00000000"

suite "hex parsing":
  test "all accepted shapes":
    let rgb = parseHexColor("#FF8000")
    check rgb.ok and not rgb.hasAlpha
    check rgb.value == color(1'f32, 128'f32 / 255, 0, 1)

    let short = parseHexColor("f80")
    # nibbles double up: 8 -> 0x88, not 0x80
    check short.ok and short.value == color(1'f32, 136'f32 / 255, 0, 1)

    let rgba = parseHexColor("#F808")
    check rgba.ok and rgba.hasAlpha
    check rgba.value.a == 136'f32 / 255

    let rrggbbaa = parseHexColor("FF800080")
    check rrggbbaa.ok and rrggbbaa.hasAlpha

  test "bad input is rejected, never asserted":
    for bad in ["", "#", "#12", "#12345", "#GGGGGG", "#FF80000", "blue"]:
      check not parseHexColor(bad).ok

  test "round trip through formatHex":
    let c = quantize8(color(0.1'f32, 0.5, 0.9, 0.25))
    let back = parseHexColor(formatHex(c))
    check back.ok
    check back.value.r == c.r and back.value.g == c.g and back.value.b == c.b

suite "hsl":
  test "primaries":
    check srgbToHsl(color(1, 0, 0, 1)) == Hsl(h: 0'f32, s: 1'f32, l: 0.5'f32)
    check srgbToHsl(color(0, 1, 0, 1)).h == 120'f32
    check srgbToHsl(color(0, 0, 1, 1)).h == 240'f32

  test "achromatic colors report no hue":
    for v in [0'f32, 0.25, 0.5, 1]:
      let hsl = srgbToHsl(color(v, v, v, 1))
      check hsl.h == 0'f32 and hsl.s == 0'f32 and hsl.l == v

  test "round trip stays on the 8-bit grid":
    for c in [color(0.2'f32, 0.4, 0.9, 1), color(0.9, 0.1, 0.3, 1),
              color(0, 0.5'f32, 1, 1)]:
      let q = quantize8(c)
      check hslToColor(srgbToHsl(q), 1'f32) == q

  test "hue wraps, s/l clamp":
    check hslToSrgb(Hsl(h: 360'f32, s: 1, l: 0.5)) ==
      hslToSrgb(Hsl(h: 0'f32, s: 1, l: 0.5))
    check hslToSrgb(Hsl(h: -120'f32, s: 1, l: 0.5)) ==
      hslToSrgb(Hsl(h: 240'f32, s: 1, l: 0.5))
    check hslToSrgb(Hsl(h: 0'f32, s: 5, l: 0.5)) ==
      hslToSrgb(Hsl(h: 0'f32, s: 1, l: 0.5))

suite "oklch":
  test "lightness extremes are black and white":
    check oklchToSrgb(Oklch(l: 0'f32, c: 0.2, h: 90)) == color(0, 0, 0)
    check oklchToSrgb(Oklch(l: 1'f32, c: 0.2, h: 90)) == color(1, 1, 1)
    check maxChroma(0'f32, 90) == 0'f32
    check maxChroma(1'f32, 90) == 0'f32

  test "out of gamut chroma is pulled in, alpha survives":
    let c = oklchToColor(Oklch(l: 0.7'f32, c: 0.4, h: 90), 0.5'f32)
    check inGamut(c)
    check c.a == quantizeChannel(0.5'f32)
    var vivid: Color
    for h in [0'f32, 60, 120, 180, 240, 300]:
      vivid = oklchToSrgb(Oklch(l: 0.6'f32, c: 0.5, h: h))
      check inGamut(vivid)

  test "grey round trip":
    let grey = color(0.5'f32, 0.5, 0.5, 1)
    let okl = srgbToOklch(grey)
    # Oklch L is perceptual: sRGB 0.5 grey sits around 0.6, not 0.5
    check okl.l > 0.55'f32 and okl.l < 0.65'f32
    check okl.c < 0.01'f32

  test "withLuminance keeps alpha":
    let c = color(0.8'f32, 0.2, 0.2, 0.3)
    # alpha survives, snapped to the 8-bit grid like every channel
    check withLuminance(c, 0.3'f32).a == quantizeChannel(0.3'f32)

suite "luminance":
  test "black is 0, white is 1":
    check relativeLuminance(color(0, 0, 0, 1)) == 0'f32
    check abs(relativeLuminance(color(1, 1, 1, 1)) - 1'f32) < 0.001'f32
