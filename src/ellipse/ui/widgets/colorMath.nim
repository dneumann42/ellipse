## Color math for pickers and palettes: Oklch (for readouts and
## gamut mapping) and HSL (the ColorPicker's working space, Win98
## Paint style).
##
## `chroma.Color` is gamma-encoded sRGB with straight alpha. Chroma's
## space conversions drop alpha, and its Oklab -> sRGB conversion does
## not clamp (out-of-gamut colors come back with negative or >1
## channels), so this module wraps them with the rules a picker needs:
## alpha is always carried through untouched, Oklch colors are
## gamut-mapped by reducing chroma at constant lightness and hue
## (never by per-channel clamping, which would shift the hue), and
## 8-bit quantization rounds instead of truncating.

import std/[math, strutils]
import chroma
export chroma

type
  Oklch* = object
    ## Oklch polar coordinates: perceived lightness / chroma / hue.
    l*: float32 ## perceived lightness, 0 (black) .. 1 (white)
    c*: float32 ## chroma, 0 (grey) .. about 0.32
    h*: float32 ## hue angle in degrees, 0 ..< 360

func clamp01*(v: float32): float32 {.inline.} =
  clamp(v, 0'f32, 1'f32)

func quantizeChannel*(v: float32): float32 {.inline.} =
  ## Round a 0..1 channel onto the 8-bit grid. Chroma's toHex
  ## truncates, which turns 77/255 (76.9999... in float) into 76.
  round(clamp01(v) * 255'f32) / 255'f32

proc quantize8*(c: Color): Color {.inline.} =
  ## Snap every channel (alpha included) to the 8-bit grid, so colors
  ## compare equal exactly after a hex/RGB round trip.
  color(quantizeChannel(c.r), quantizeChannel(c.g), quantizeChannel(c.b),
        quantizeChannel(c.a))

func inGamut*(c: Color; eps = 0'f32): bool {.inline.} =
  c.r >= -eps and c.g >= -eps and c.b >= -eps and
    c.r <= 1 + eps and c.g <= 1 + eps and c.b <= 1 + eps

proc srgbToOklch*(c: Color): Oklch =
  ## The color's Oklch coordinates. The hue of a near-grey is noise
  ## (atan2 of two ~0 values); callers that offer a hue control must
  ## remember the last chromatic hue themselves (see ColorPicker).
  let polar = c.polarOklab
  result.l = clamp01(polar.L)
  result.c = max(0'f32, polar.C)
  result.h = polar.h mod 360'f32
  if result.h < 0'f32:
    result.h += 360'f32

proc rawOklch(L, C, h: float32): Color =
  polarOklab(L, C, h).color

proc oklchToSrgb*(okl: Oklch): Color =
  ## Gamut-mapped sRGB for `okl` (unquantized, alpha 1): chroma is
  ## reduced at constant lightness and hue until the color is inside
  ## sRGB. At the lightness extremes the only in-gamut chroma is 0.
  let L = clamp01(okl.l)
  if L <= 0'f32:
    return color(0, 0, 0)
  if L >= 1'f32:
    return color(1, 1, 1)
  var h = okl.h mod 360'f32
  if h < 0'f32:
    h += 360'f32
  var raw = rawOklch(L, max(0'f32, okl.c), h)
  if not raw.inGamut:
    var lo = 0'f32
    var hi = max(0'f32, okl.c)
    for _ in 0 ..< 24:
      let mid = (lo + hi) / 2
      if rawOklch(L, mid, h).inGamut:
        lo = mid
      else:
        hi = mid
    raw = rawOklch(L, lo, h)
  color(clamp01(raw.r), clamp01(raw.g), clamp01(raw.b))

proc oklchToColor*(okl: Oklch; alpha: float32): Color {.inline.} =
  ## The 8-bit-grid color a picker stores: gamut-mapped, quantized,
  ## with the caller's alpha carried through.
  let srgb = oklchToSrgb(okl)
  quantize8(color(srgb.r, srgb.g, srgb.b, clamp01(alpha)))

proc maxChroma*(L, h: float32): float32 =
  ## The largest chroma inside sRGB at this lightness and hue.
  let L = clamp01(L)
  if L <= 0'f32 or L >= 1'f32:
    return 0'f32
  var hh = h mod 360'f32
  if hh < 0'f32:
    hh += 360'f32
  if rawOklch(L, 0.4'f32, hh).inGamut:
    return 0.4'f32
  var lo = 0'f32
  var hi = 0.4'f32
  for _ in 0 ..< 22:
    let mid = (lo + hi) / 2
    if rawOklch(L, mid, hh).inGamut:
      lo = mid
    else:
      hi = mid
  lo

proc maxChromaForHue*(h: float32): float32 =
  ## The largest chroma reachable at any lightness for this hue; the
  ## saturation axis of a picker square scales by this, so the square
  ## always spans the full gamut slice for its hue.
  var L = 0.05'f32
  while L <= 0.951'f32:
    result = max(result, maxChroma(L, h))
    L += 0.025'f32

proc withLuminance*(c: Color; luminance: float32): Color =
  ## The same hue and chroma (reduced to fit) at a new perceived
  ## lightness, alpha preserved. Greys have no hue to preserve; the
  ## picker remembers one instead of using this directly.
  let okl = srgbToOklch(c)
  oklchToColor(Oklch(l: luminance, c: okl.c, h: okl.h), c.a)

func relativeLuminance*(c: Color): float32 {.inline.} =
  ## WCAG relative luminance: linear-light Y, 0 (black) .. 1 (white).
  clamp01(c.xyz.y / 100'f32)

func setAlpha*(c: Color; alpha: float32): Color {.inline.} =
  color(c.r, c.g, c.b, clamp01(alpha))

type
  Hsl* = object
    ## HSL coordinates in the Win98 Paint sense: hue angle, saturation
    ## (0 = grey .. 1 = fully saturated) and luminance (the classic
    ## HSL lightness, 0 = black .. 1 = white). The whole unit square
    ## of (s, l) at a fixed hue is inside sRGB, which is what makes a
    ## square picker field possible without gamut mapping.
    h*: float32 ## hue angle in degrees, 0 ..< 360
    s*: float32 ## saturation, 0 .. 1
    l*: float32 ## luminance / lightness, 0 .. 1

proc srgbToHsl*(c: Color): Hsl =
  ## The color's HSL coordinates. Achromatic colors (s == 0: greys,
  ## black, white) report h == 0; callers that offer a hue control
  ## must remember the last chromatic hue themselves (see
  ## ColorPicker's pickerHues).
  let mx = max(c.r, max(c.g, c.b))
  let mn = min(c.r, min(c.g, c.b))
  let d = mx - mn
  result.l = clamp01((mx + mn) / 2)
  if d <= 0'f32:
    return Hsl(h: 0'f32, s: 0'f32, l: result.l)
  result.s = clamp01(if result.l <= 0.5'f32: d / (mx + mn)
                     else: d / (2'f32 - mx - mn))
  if mx == c.r:
    result.h = 60'f32 * (((c.g - c.b) / d) mod 6'f32)
  elif mx == c.g:
    result.h = 60'f32 * ((c.b - c.r) / d + 2'f32)
  else:
    result.h = 60'f32 * ((c.r - c.g) / d + 4'f32)
  result.h = result.h mod 360'f32
  if result.h < 0'f32:
    result.h += 360'f32

proc hslToSrgb*(hsl: Hsl): Color =
  ## Unquantized sRGB for the given HSL (alpha 1); hue wraps, s/l clamp.
  let s = clamp01(hsl.s)
  let l = clamp01(hsl.l)
  if s <= 0'f32:
    return color(l, l, l)
  var h = hsl.h mod 360'f32
  if h < 0'f32:
    h += 360'f32
  let chroma = (1'f32 - abs(2'f32 * l - 1'f32)) * s
  let x = chroma * (1'f32 - abs((h / 60'f32) mod 2'f32 - 1'f32))
  let m = l - chroma / 2
  var r, g, b: float32
  if h < 60'f32: (r, g, b) = (chroma, x, 0'f32)
  elif h < 120'f32: (r, g, b) = (x, chroma, 0'f32)
  elif h < 180'f32: (r, g, b) = (0'f32, chroma, x)
  elif h < 240'f32: (r, g, b) = (0'f32, x, chroma)
  elif h < 300'f32: (r, g, b) = (x, 0'f32, chroma)
  else: (r, g, b) = (chroma, 0'f32, x)
  color(clamp01(r + m), clamp01(g + m), clamp01(b + m))

proc hslToColor*(hsl: Hsl; alpha: float32): Color {.inline.} =
  ## The 8-bit-grid color a picker stores for the given HSL, with the
  ## caller's alpha carried through.
  quantize8(setAlpha(hslToSrgb(hsl), alpha))

func hexDigitValue(ch: char): int =
  case ch
  of '0' .. '9': ord(ch) - ord('0')
  of 'a' .. 'f': ord(ch) - ord('a') + 10
  of 'A' .. 'F': ord(ch) - ord('A') + 10
  else: -1

proc parseHexColor*(text: string): tuple[ok: bool, value: Color, hasAlpha: bool] =
  ## Parse `#RGB`, `#RGBA`, `#RRGGBB` or `#RRGGBBAA` (the leading
  ## `#` is optional). Unlike chroma's parsers this never asserts: the
  ## length and digits are validated first, so bad input is just
  ## `ok == false`. 6-digit forms report `hasAlpha == false` so a
  ## picker can keep the current alpha when the user types RGB only.
  let t = text.strip
  let digits = if t.startsWith("#"): t[1 .. ^1] else: t
  if digits.len notin {3, 4, 6, 8}:
    return (false, color(0, 0, 0, 0), false)
  for ch in digits:
    if hexDigitValue(ch) < 0:
      return (false, color(0, 0, 0, 0), false)
  proc pair(at: int): float32 =
    float32(hexDigitValue(digits[at]) * 16 + hexDigitValue(digits[at + 1])) / 255'f32
  proc nibble(at: int): float32 =
    float32(hexDigitValue(digits[at]) * 17) / 255'f32
  case digits.len
  of 3:
    (true, color(nibble(0), nibble(1), nibble(2)), false)
  of 4:
    (true, color(nibble(0), nibble(1), nibble(2), nibble(3)), true)
  of 6:
    (true, color(pair(0), pair(2), pair(4)), false)
  else:
    (true, color(pair(0), pair(2), pair(4), pair(6)), true)

proc hexPair(v: float32): string =
  const digits = "0123456789ABCDEF"
  let n = int(round(clamp01(v) * 255'f32))
  result = $digits[n div 16] & digits[n mod 16]

proc formatHex*(c: Color): string =
  ## `#RRGGBB` with channels rounded to the 8-bit grid (chroma's
  ## toHtmlHex truncates; see quantizeChannel).
  "#" & hexPair(c.r) & hexPair(c.g) & hexPair(c.b)

proc formatHexAlpha*(c: Color): string =
  formatHex(c) & hexPair(c.a)
