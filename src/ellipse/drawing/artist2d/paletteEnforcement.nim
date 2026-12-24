## Optional palette enforcement for the built-in 2D shaders: when a
## palette is set, every fragment drawn through the builtin (or
## builtin SDF) shader snaps to the nearest palette color by squared
## RGB distance on the un-premultiplied color; alpha is preserved, so
## transparency and anti-aliased coverage survive and palette colors
## are exact fixed points. Any number of entries works (the palette
## is a 1 x N texture the fragment shader scans). Clear colors snap
## too. Custom shaders are unaffected: enforcement is a property of
## the builtin shader pair, so a custom shader opts out by design.

func clampChannel01(v: float32): float32 {.inline.} =
  max(0'f32, min(1'f32, v))

proc nearestPaletteColorIndex*(palette: openArray[chroma.Color];
                                ink: chroma.Color): int =
  ## index of the nearest palette entry to ink's straight
  ## (un-premultiplied) RGB, or -1 for an empty palette. This is the
  ## CPU mirror of the palette shaders' distance.
  if palette.len == 0:
    return -1
  var bestDist = high(float32)
  for i, candidate in palette:
    let dr = ink.r - candidate.r
    let dg = ink.g - candidate.g
    let db = ink.b - candidate.b
    let dist = dr * dr + dg * dg + db * db
    if dist < bestDist:
      bestDist = dist
      result = i
  result = if bestDist == high(float32): -1 else: result

proc nearestPaletteColor*(palette: openArray[chroma.Color];
                          ink: chroma.Color): chroma.Color =
  ## ink snapped to the nearest palette RGB, alpha kept as-is;
  ## an empty palette returns ink unchanged
  let index = palette.nearestPaletteColorIndex(ink)
  if index < 0:
    return ink
  color(palette[index].r, palette[index].g, palette[index].b, ink.a)

func paletteActive*(artist: Artist2D): bool {.inline.} =
  ## whether palette enforcement is currently on for this artist
  artist.paletteTexture != nil

func enforcedPalette*(artist: Artist2D): seq[chroma.Color] =
  ## copy of the enforced palette colors (empty when inactive)
  artist.paletteColors

proc clearPalette*(artist: Artist2D) =
  ## turns enforcement off; between frames only, like shader creation
  artist.requireIdle()
  if artist.paletteTexture != nil:
    artist.destroyTexture(artist.paletteTexture)
    artist.paletteTexture = nil
  artist.paletteColors = @[]

proc setPalette*(artist: Artist2D; colors: openArray[chroma.Color]) =
  ## enforces colors (any count >= 1; empty clears -- see clearPalette)
  ## on every builtin-shader draw and frame clear from now on.
  ## Between frames only. Channels are clamped to 0..1; entry alpha
  ## is ignored (matching is by RGB, output alpha comes from the
  ## drawn fragment).
  artist.requireIdle()
  if colors.len == 0:
    artist.clearPalette()
    return
  for ink in colors:
    for channel in [ink.r, ink.g, ink.b]:
      if classify(channel) in {fcNan, fcInf, fcNegInf}:
        raise newException(SDLError, "Palette colors must be finite")
  if artist.builtinPalette == nil:
    artist.builtinPalette = artist.createShader(BasicPaletteFragment,
      fragmentParams = true, fragmentSamplers = 2'u32)
    try:
      artist.builtinSdfPalette = artist.createShader(SdfPaletteFragment, SdfVertex,
        fragmentParams = true, fragmentSamplers = 2'u32)
    except SDLError:
      artist.destroyShader(artist.builtinPalette)
      artist.builtinPalette = nil
      raise
  var pixels = newSeq[uint8](colors.len * 4)
  var snapped = newSeq[chroma.Color](colors.len)
  for i, ink in colors:
    snapped[i] = color(clampChannel01(ink.r), clampChannel01(ink.g),
                       clampChannel01(ink.b), 1'f32)
    pixels[i * 4] = uint8(int(round(snapped[i].r * 255'f32)))
    pixels[i * 4 + 1] = uint8(int(round(snapped[i].g * 255'f32)))
    pixels[i * 4 + 2] = uint8(int(round(snapped[i].b * 255'f32)))
    pixels[i * 4 + 3] = 255'u8
  let fresh = artist.createTexture(colors.len, 1, pixels, Nearest)
  if artist.paletteTexture != nil:
    artist.destroyTexture(artist.paletteTexture)
  artist.paletteTexture = fresh
  artist.paletteColors = snapped

proc paletteVariant(artist: Artist2D; shader: Shader2D): Shader2D {.inline.} =
  ## the palette-enforcing counterpart of a builtin shader
  if shader == artist.builtinSdf: artist.builtinSdfPalette
  else: artist.builtinPalette
