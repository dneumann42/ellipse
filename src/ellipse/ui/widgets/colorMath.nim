## chroma drops alpha and doesn't clamp Oklab -> sRGB, so here:
## alpha always carried through, Oklch gamut-mapped by cutting
## chroma at constant L/hue (not per-channel clamp, that shifts
## hue), and channels rounded, not truncated.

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
  ## round, don't truncate: chroma's toHex turns 77/255 (76.999... as a float) into 76
  round(clamp01(v) * 255'f32) / 255'f32

proc quantize8*(c: Color): Color {.inline.} =
  ## alpha too, so colors compare equal exactly after a hex round trip
  color(quantizeChannel(c.r), quantizeChannel(c.g), quantizeChannel(c.b),
        quantizeChannel(c.a))

func inGamut*(c: Color; eps = 0'f32): bool {.inline.} =
  c.r >= -eps and c.g >= -eps and c.b >= -eps and
    c.r <= 1 + eps and c.g <= 1 + eps and c.b <= 1 + eps

proc srgbToOklch*(c: Color): Oklch =
  ## a near-grey's hue is noise (atan2 of ~0s) — hue-control callers
  ## must remember the last chromatic hue themselves (see ColorPicker)
  let polar = c.polarOklab
  result.l = clamp01(polar.L)
  result.c = max(0'f32, polar.C)
  result.h = polar.h mod 360'f32
  if result.h < 0'f32:
    result.h += 360'f32

proc rawOklch(L, C, h: float32): Color =
  polarOklab(L, C, h).color

proc oklchToSrgb*(okl: Oklch): Color =
  ## chroma cut at constant L/hue until in gamut; at the L extremes only chroma 0 fits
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
  let srgb = oklchToSrgb(okl)
  quantize8(color(srgb.r, srgb.g, srgb.b, clamp01(alpha)))

proc maxChroma*(L, h: float32): float32 =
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
  ## max over L for this hue; a picker square scales its saturation axis by this
  var L = 0.05'f32
  while L <= 0.951'f32:
    result = max(result, maxChroma(L, h))
    L += 0.025'f32

proc withLuminance*(c: Color; luminance: float32): Color =
  ## same hue/chroma (fit-reduced) at a new L, alpha kept. greys have
  ## no hue to preserve — picker remembers one instead
  let okl = srgbToOklch(c)
  oklchToColor(Oklch(l: luminance, c: okl.c, h: okl.h), c.a)

func relativeLuminance*(c: Color): float32 {.inline.} =
  clamp01(c.xyz.y / 100'f32)

func setAlpha*(c: Color; alpha: float32): Color {.inline.} =
  color(c.r, c.g, c.b, clamp01(alpha))

type
  Hsl* = object
    ## whole (s,l) square at fixed hue is inside sRGB — that's why a
    ## square picker needs no gamut mapping
    h*: float32 ## hue angle in degrees, 0 ..< 360
    s*: float32 ## saturation, 0 .. 1
    l*: float32 ## luminance / lightness, 0 .. 1

proc srgbToHsl*(c: Color): Hsl =
  ## achromatic (grey/black/white) reports h=0 — hue-control callers
  ## must remember the last hue themselves (ColorPicker's pickerHues)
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
  quantize8(setAlpha(hslToSrgb(hsl), alpha))

func hexDigitValue(ch: char): int =
  case ch
  of '0' .. '9': ord(ch) - ord('0')
  of 'a' .. 'f': ord(ch) - ord('a') + 10
  of 'A' .. 'F': ord(ch) - ord('A') + 10
  else: -1

proc parseHexColor*(text: string): tuple[ok: bool, value: Color, hasAlpha: bool] =
  ## never asserts (chroma's do): length/Digits checked first, bad input
  ## is just ok=false. 6-digit forms give hasAlpha=false so the caller can
  ## keep the current alpha when the user typed RGB only.
  let t = text.strip
  let Digits = if t.startsWith("#"): t[1 .. ^1] else: t
  if Digits.len notin {3, 4, 6, 8}:
    return (false, color(0, 0, 0, 0), false)
  for ch in Digits:
    if hexDigitValue(ch) < 0:
      return (false, color(0, 0, 0, 0), false)
  proc pair(at: int): float32 =
    float32(hexDigitValue(Digits[at]) * 16 + hexDigitValue(Digits[at + 1])) / 255'f32
  proc nibble(at: int): float32 =
    float32(hexDigitValue(Digits[at]) * 17) / 255'f32
  case Digits.len
  of 3:
    (true, color(nibble(0), nibble(1), nibble(2)), false)
  of 4:
    (true, color(nibble(0), nibble(1), nibble(2), nibble(3)), true)
  of 6:
    (true, color(pair(0), pair(2), pair(4)), false)
  else:
    (true, color(pair(0), pair(2), pair(4), pair(6)), true)

proc hexPair(v: float32): string =
  const Digits = "0123456789ABCDEF"
  let n = int(round(clamp01(v) * 255'f32))
  result = $Digits[n div 16] & Digits[n mod 16]

proc formatHex*(c: Color): string =
  ## rounded, not truncated (see quantizeChannel)
  "#" & hexPair(c.r) & hexPair(c.g) & hexPair(c.b)

proc formatHexAlpha*(c: Color): string =
  formatHex(c) & hexPair(c.a)
