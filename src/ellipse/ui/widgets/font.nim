import std/[hashes, math, tables, unicode]
export Rune  ## IconGlyph consumers need the Rune type.
import sdl3
import bumpy, chroma
import ../../drawing/artist2d

when defined(windows):
  const TtfLibrary = "SDL3_ttf.dll"
elif defined(macosx):
  const TtfLibrary = "libSDL3_ttf.dylib"
else:
  const TtfLibrary = "libSDL3_ttf.so(|.0)"

type TtfFont = distinct pointer

{.push cdecl, dynlib: TtfLibrary.}
proc initTtf(): bool {.importc: "TTF_Init".}
proc openFontIO(source: IOStream; closeSource: bool; size: cfloat): TtfFont
  {.importc: "TTF_OpenFontIO".}
proc setFontSize(font: TtfFont; size: cfloat): bool {.importc: "TTF_SetFontSize".}
proc setFontHinting(font: TtfFont; hinting: cint) {.importc: "TTF_SetFontHinting".}
proc fontHasGlyph(font: TtfFont; ch: uint32): bool {.importc: "TTF_FontHasGlyph".}
proc fontAscent(font: TtfFont): cint {.importc: "TTF_GetFontAscent".}
proc fontDescent(font: TtfFont): cint {.importc: "TTF_GetFontDescent".}
proc glyphMetrics(font: TtfFont; ch: uint32; minX, maxX, minY, maxY, advance: var cint):
    bool {.importc: "TTF_GetGlyphMetrics".}
proc glyphKerning(font: TtfFont; previous, ch: uint32; kerning: var cint): bool
  {.importc: "TTF_GetGlyphKerning".}
proc glyphImage(font: TtfFont; ch: uint32; kind: var cint): ptr Surface
  {.importc: "TTF_GetGlyphImage".}
proc closeFont(font: TtfFont) {.importc: "TTF_CloseFont".}
{.pop.}

const
  ReferencePixels = 512'f32
  HintingLight = 1'i32
  HintingNone = 3'i32
  PageSize = 1024
  Replacement = Rune(0xFFFD)

type
  FontFaceRole* = enum
    FaceText,
    FaceIcon  ## icons win in PUA: text fonts park alternates there
              ## (Inter carries 745) that would silently shadow icon glyphs

  IconGlyph* = distinct Rune
    ## a codepoint, usually PUA. Rune(glyph), or embed via IconText() / &

  GlyphInkBox* = object
    ## em units: left/right from pen, top/bottom from baseline (bottom negative below it)
    left*, right*, top*, bottom*, advance*: float32
    found*: bool

  FontFace = ref object
    data: string
    metrics, raster: TtfFont
    rasterSize: float32
    ascent, descent: float32
    role: FontFaceRole

  Placement = object
    face: int
    advance: float32
    inkLeft, inkRight, inkTop, inkBottom: float32
    found: bool

  GlyphKey = tuple[ch: Rune, pixels: int32]

  Glyph = object
    page: int
    region: bumpy.Rect
    left, top: float32
    pixels: float32
      ## raster ppem; drawn back through pixels/size, so one bitmap can
      ## serve two sizes that round to the same ppem

  AtlasPage = object
    texture: Texture2D
    pixels: seq[ColorRGBA]
    cursorX, cursorY, shelf: int
    dirty: tuple[x0, y0, x1, y1: int]

  WidgetFont* = ref object
    faces: seq[FontFace]
    owner: Artist2D
    pages: seq[AtlasPage]
    glyphs: Table[GlyphKey, Glyph]
    placements: Table[Rune, Placement]
    asciiPlacements: array[128, Placement] ## direct-indexed fast path (most text)
    asciiValid: array[128, bool]
    kerning: Table[(Rune, Rune), float32]
    flushes*: int
    pendingScratch: seq[tuple[glyph: Glyph, x: float32]]
    runesScratch: seq[Rune]

proc openFace(data: string; role = FaceText): FontFace =
  if data.len == 0: raise newException(ValueError, "Widget font data is empty")
  if not initTtf(): failSDL("Initialize SDL_ttf")
  result = FontFace(data: data, role: role)
  for which in 0 .. 1:
    let source = ioFromConstMem(result.data.cstring, result.data.len.csize_t)
    if source == nil: failSDL("Open widget font data")
    let font = openFontIO(source, true, ReferencePixels)
    if pointer(font) == nil: failSDL("Read widget font")
    if which == 0:
      setFontHinting(font, HintingNone)
      result.metrics = font
    else:
      setFontHinting(font, HintingLight)
      result.raster = font
      result.rasterSize = ReferencePixels
  result.ascent = fontAscent(result.metrics).float32 / ReferencePixels
  result.descent = -fontDescent(result.metrics).float32 / ReferencePixels

proc addFace(font: WidgetFont; data: string; role: FontFaceRole) =
  font.faces.add openFace(data, role)
  font.placements.clear()
  reset(font.asciiValid)
  font.kerning.clear()

proc addFallback*(font: WidgetFont; data: string) =
  ## for codepoints earlier faces lack; never overrides them
  font.addFace(data, FaceText)

proc addIconFace*(font: WidgetFont; data: string) =
  ## PUA glyphs here win over text faces; missing ones fall through
  font.addFace(data, FaceIcon)

proc loadWidgetFontData*(artist: Artist2D; data: string;
                         fallbacks: openArray[string] = [];
                         icons: openArray[string] = []): WidgetFont =
  ## primary, then icons, then fallbacks (PUA still prefers icons)
  result = WidgetFont(owner: artist)
  result.faces.add openFace(data)
  for extra in icons: result.addIconFace(extra)
  for extra in fallbacks: result.addFallback(extra)

proc loadWidgetFont*(artist: Artist2D; path: string;
                     fallbacks: openArray[string] = [];
                     icons: openArray[string] = []): WidgetFont =
  artist.loadWidgetFontData(readFile(path), fallbacks, icons)

proc close*(font: WidgetFont) =
  if font == nil: return
  for page in font.pages.mitems:
    if page.texture != nil:
      if font.owner != nil:
        try:
          font.owner.destroyTexture(page.texture)
        except SDLError:
          discard
      page.texture = nil
  for face in font.faces:
    if cast[pointer](face.metrics) != nil:
      closeFont(face.metrics)
      face.metrics = cast[TtfFont](nil)
    if cast[pointer](face.raster) != nil:
      closeFont(face.raster)
      face.raster = cast[TtfFont](nil)
  font.faces.setLen(0)
  font.pages.setLen(0)
  font.glyphs.clear()
  font.placements.clear()
  font.kerning.clear()
  font.pendingScratch.setLen(0)
  font.runesScratch.setLen(0)

func isPrivateUse*(ch: Rune): bool =
  let cp = int32(ch)
  (cp >= 0xE000 and cp <= 0xF8FF) or
    (cp >= 0xF0000 and cp <= 0xFFFFD) or
    (cp >= 0x100000 and cp <= 0x10FFFD)

func rune*(glyph: IconGlyph): Rune =
  Rune(glyph)

func `==`*(a, b: IconGlyph): bool =
  Rune(a) == Rune(b)

func hash*(glyph: IconGlyph): Hash =
  hash(Rune(glyph))

func IconText*(glyph: IconGlyph): string =
  ## one-rune string for labels; sizes at text size, ~1em wide in most icon fonts
  $Rune(glyph)

proc `&`*(text: string; glyph: IconGlyph): string =
  text & IconText(glyph)

proc `&`*(glyph: IconGlyph; text: string): string =
  IconText(glyph) & text

proc placement(font: WidgetFont; ch: Rune): Placement =
  if uint32(ch) < 128 and font.asciiValid[int32(ch)]:
    return font.asciiPlacements[int32(ch)]
  let cached = font.placements.getOrDefault(ch, Placement(face: -1))
  if cached.face >= 0:
    if uint32(ch) < 128:
      font.asciiPlacements[int32(ch)] = cached
      font.asciiValid[int32(ch)] = true
    return cached
  var order: seq[int]
  if isPrivateUse(ch):
    for index, face in font.faces:
      if face.role == FaceIcon: order.add index
  for index in 0 ..< font.faces.len:
    if index notin order: order.add index
  for index in order:
    let face = font.faces[index]
    if fontHasGlyph(face.metrics, uint32(ch)):
      var minX, maxX, minY, maxY, advance: cint
      if glyphMetrics(face.metrics, uint32(ch), minX, maxX, minY, maxY, advance):
        result = Placement(face: index, advance: advance.float32 / ReferencePixels,
          found: true,
          inkLeft: minX.float32 / ReferencePixels,
          inkRight: maxX.float32 / ReferencePixels,
          inkTop: maxY.float32 / ReferencePixels,
          inkBottom: minY.float32 / ReferencePixels)
        break
  if not result.found and ch != Replacement and ch != Rune('?'):
    let fallback = if font.placement(Replacement).found: Replacement else: Rune('?')
    result = font.placement(fallback)
    result.found = false
  font.placements[ch] = result
  if uint32(ch) < 128:
    font.asciiPlacements[int32(ch)] = result
    font.asciiValid[int32(ch)] = true

proc shown(font: WidgetFont; ch: Rune): Rune =
  if font.placement(ch).found: ch
  elif font.placement(Replacement).found: Replacement
  else: Rune('?')

proc hasGlyph*(font: WidgetFont; ch: Rune): bool =
  font != nil and font.faces.len > 0 and font.placement(ch).found

proc hasGlyph*(font: WidgetFont; glyph: IconGlyph): bool =
  font.hasGlyph(Rune(glyph))

proc faceOf*(font: WidgetFont; ch: Rune): int =
  ## face index, or -1 when no face has it
  if font == nil or font.faces.len == 0: return -1
  let place = font.placement(ch)
  if place.found: place.face else: -1

proc glyphInkBox*(font: WidgetFont; ch: Rune): GlyphInkBox =
  ## found=false (zero bounds) if no face has it — the Replacement
  ## glyph drawing would show is not reported
  if font == nil or font.faces.len == 0: return
  let place = font.placement(ch)
  if not place.found: return
  GlyphInkBox(left: place.inkLeft, right: place.inkRight,
    top: place.inkTop, bottom: place.inkBottom,
    advance: place.advance, found: true)

proc glyphInkBox*(font: WidgetFont; glyph: IconGlyph): GlyphInkBox =
  font.glyphInkBox(Rune(glyph))

proc kernPlaced(font: WidgetFont; a: Placement; previous: Rune;
                  b: Placement; ch: Rune): float32 =
  let key = (previous, ch)
  let cached = font.kerning.getOrDefault(key, NaN)
  if cached == cached: return cached
  if a.found and b.found and a.face == b.face:
    var amount: cint
    if glyphKerning(font.faces[a.face].metrics, uint32(previous), uint32(ch), amount):
      result = amount.float32 / ReferencePixels
  font.kerning[key] = result


proc ascent*(font: WidgetFont; size: float32): float32 =
  if font == nil or font.faces.len == 0: return
  font.faces[0].ascent * size

proc lineHeight*(font: WidgetFont; size: float32): float32 =
  if font == nil or font.faces.len == 0: return size
  (font.faces[0].ascent + font.faces[0].descent) * size

proc textWidthRunes*(font: WidgetFont; chars: openArray[Rune]; size: float32): float32 =
  if font == nil or font.faces.len == 0: return
  let repl = font.placement(Replacement)
  let fallbackCh = if repl.found: Replacement else: Rune('?')
  let fallbackPlace = if repl.found: repl else: font.placement(Rune('?'))
  var previous = Rune(0)
  var prevPlace = Placement(face: -1)
  var first = true
  for raw in chars:
    var place = font.placement(raw)
    let ch = if place.found: raw else: fallbackCh
    if ch != raw: place = fallbackPlace
    if not first: result += font.kernPlaced(prevPlace, previous, place, ch)
    result += place.advance
    previous = ch
    prevPlace = place
    first = false
  result *= size

proc textWidth*(font: WidgetFont; text: string; size: float32): float32 =
  if font == nil or font.faces.len == 0: return
  let repl = font.placement(Replacement)
  let fallbackCh = if repl.found: Replacement else: Rune('?')
  let fallbackPlace = if repl.found: repl else: font.placement(Rune('?'))
  var previous = Rune(0)
  var prevPlace = Placement(face: -1)
  var first = true
  for raw in text.runes:
    var place = font.placement(raw)
    let ch = if place.found: raw else: fallbackCh
    if ch != raw: place = fallbackPlace
    if not first: result += font.kernPlaced(prevPlace, previous, place, ch)
    result += place.advance
    previous = ch
    prevPlace = place
    first = false
  result *= size

proc reserve(font: WidgetFont; width, height: int): tuple[page, x, y: int] =
  if width + 2 > PageSize or height + 2 > PageSize: return (-1, 0, 0)
  for attempt in 0 .. 1:
    if font.pages.len > 0:
      let index = font.pages.high
      template page: untyped = font.pages[index]
      if page.cursorX + width + 2 > PageSize:
        page.cursorX = 0
        page.cursorY += page.shelf
        page.shelf = 0
      if page.cursorY + height + 2 <= PageSize:
        result = (index, page.cursorX + 1, page.cursorY + 1)
        page.cursorX += width + 2
        page.shelf = max(page.shelf, height + 2)
        return
    font.pages.add AtlasPage(pixels: newSeq[ColorRGBA](PageSize * PageSize),
      dirty: (PageSize, PageSize, 0, 0))
  (-1, 0, 0)

proc rasterize(font: WidgetFont; ch: Rune; pixels: int32): Glyph =
  result.page = -1
  let place = font.placement(ch)
  let face = font.faces[place.face]
  if face.rasterSize != pixels.float32:
    if not setFontSize(face.raster, pixels.float32): return
    face.rasterSize = pixels.float32
  var minX, maxX, minY, maxY, advance: cint
  if not glyphMetrics(face.raster, uint32(ch), minX, maxX, minY, maxY, advance): return
  var kind: cint
  let image = glyphImage(face.raster, uint32(ch), kind)
  if image == nil: return
  let rgba = convertSurface(image, PIXELFORMAT_RGBA32)
  destroySurface(image)
  if rgba == nil: return
  defer: destroySurface(rgba)
  let width = rgba.w.int
  let height = rgba.h.int
  if width <= 0 or height <= 0: return
  let spot = font.reserve(width, height)
  if spot.page < 0: return
  template page: untyped = font.pages[spot.page]
  let source = cast[ptr UncheckedArray[ColorRGBA]](rgba.pixels)
  let sourceStride = int(rgba.pitch) div 4
  for row in 0 ..< height:
    let sourceRow = row * sourceStride
    let destRow = (spot.y + row) * PageSize + spot.x
    for col in 0 ..< width:
      page.pixels[destRow + col] = ColorRGBA(r: 255, g: 255, b: 255,
        a: source[sourceRow + col].a)
  page.dirty = (min(page.dirty.x0, spot.x), min(page.dirty.y0, spot.y),
    max(page.dirty.x1, spot.x + width), max(page.dirty.y1, spot.y + height))
  result = Glyph(page: spot.page,
    region: bumpy.rect(spot.x.float32, spot.y.float32, width.float32, height.float32),
    left: minX.float32, top: maxY.float32)

proc glyph(font: WidgetFont; ch: Rune; size, scale: float32): Glyph =
  ## rasterise at whole px: hinting only works on the pixel grid, a
  ## fractional ppem hints badly and resamples. drawn back at its own
  ## size, so <0.5px off what was asked for
  let pixels = max(1'i32, int32(round(size * scale)))
  let key: GlyphKey = (ch, pixels)
  let hit = font.glyphs.getOrDefault(key, Glyph(page: -2))
  if hit.page != -2: return hit
  result = font.rasterize(ch, pixels)
  if result.page >= 0:
    result.pixels = pixels.float32
  font.glyphs[key] = result

proc flush(font: WidgetFont; artist: Artist2D) =
  for page in font.pages.mitems:
    if page.dirty.x1 <= page.dirty.x0: continue
    inc font.flushes
    if page.texture == nil:
      page.texture = artist.createTexture(PageSize, PageSize, page.pixels)
    else:
      artist.updateTexture(page.texture, (page.dirty.x0, page.dirty.y0,
        page.dirty.x1 - page.dirty.x0, page.dirty.y1 - page.dirty.y0), page.pixels)
    page.dirty = (PageSize, PageSize, 0, 0)

proc blitGlyph(font: WidgetFont; artist: Artist2D; glyph: Glyph;
               destination: bumpy.Rect; ink: chroma.Color) =
  if glyph.page < 0 or glyph.page >= font.pages.len: return
  let texture = font.pages[glyph.page].texture
  if texture == nil: return
  artist.draw(texture.sprite(glyph.region), destination,
    DrawOptions(tint: some(ink)))

proc drawWidgetRunes*(font: WidgetFont; artist: Artist2D; chars: openArray[Rune];
                     bounds: bumpy.Rect; size: float32; ink: chroma.Color) =
  if font == nil or font.faces.len == 0 or size <= 0 or artist == nil: return
  if font.owner != artist:
    font.owner = artist
    font.pages.setLen(0)
    font.glyphs.clear()
  let scale = max(artist.pixelScale(), 0.25'f32)
  let height = font.lineHeight(size)
  let baseline = (bounds.y + (bounds.h - height) / 2 + font.ascent(size)) * scale
  let edge = bounds.x + bounds.w + 0.5
  font.pendingScratch.setLen(0)
  template pending: untyped = font.pendingScratch
  var pen = bounds.x
  let repl = font.placement(Replacement)
  let fallbackCh = if repl.found: Replacement else: Rune('?')
  let fallbackPlace = if repl.found: repl else: font.placement(Rune('?'))
  var previous = Rune(0)
  var prevPlace = Placement(face: -1)
  var first = true
  for raw in chars:
    var place = font.placement(raw)
    let ch = if place.found: raw else: fallbackCh
    if ch != raw: place = fallbackPlace
    if not first: pen += font.kernPlaced(prevPlace, previous, place, ch) * size
    let advance = place.advance * size
    if pen + advance > edge: break
    pending.add (font.glyph(ch, size, scale), pen)
    pen += advance
    previous = ch
    prevPlace = place
    first = false
  font.flush(artist)
  for entry in pending:
    let glyph = entry.glyph
    if glyph.page < 0 or font.pages[glyph.page].texture == nil: continue
    # snap to device grid so hinted stems sit on texels and the sampler doesn't resample
    let unit = scale * size / glyph.pixels
    let x = round(entry.x * scale + glyph.left * unit)
    let y = round(baseline - glyph.top * unit)
    let destination = bumpy.rect(x / scale, y / scale,
      glyph.region.w * unit / scale, glyph.region.h * unit / scale)
    font.blitGlyph(artist, glyph, destination, ink)

proc drawWidgetText*(font: WidgetFont; artist: Artist2D; text: string;
                     bounds: bumpy.Rect; size: float32; ink: chroma.Color) =
  if font == nil: return
  font.runesScratch.setLen(0)
  for raw in text.runes:
    font.runesScratch.add raw
  font.drawWidgetRunes(artist, font.runesScratch, bounds, size, ink)

proc drawIcon*(font: WidgetFont; artist: Artist2D; ch: Rune;
               bounds: bumpy.Rect; ink: chroma.Color) =
  ## fits the ink box (not the em square) into bounds, aspect kept,
  ## device-snapped. inline icons: text run instead, at text size.
  ## missing codepoint draws the Replacement glyph; check hasGlyph first.
  if font == nil or font.faces.len == 0 or artist == nil: return
  if bounds.w <= 0 or bounds.h <= 0: return
  if font.owner != artist:
    font.owner = artist
    font.pages.setLen(0)
    font.glyphs.clear()
  let shownCh = font.shown(ch)
  let place = font.placement(shownCh)
  let inkW = place.inkRight - place.inkLeft
  let inkH = place.inkTop - place.inkBottom
  if inkW <= 0 or inkH <= 0: return
  let scale = max(artist.pixelScale(), 0.25'f32)
  let emSize = min(bounds.w / inkW, bounds.h / inkH)
  if emSize <= 0: return
  let glyph = font.glyph(shownCh, emSize, scale)
  if glyph.page < 0 or glyph.pixels <= 0: return
  font.flush(artist)
  let centreX = bounds.x + bounds.w / 2
  let centreY = bounds.y + bounds.h / 2
  let originX = centreX - (place.inkLeft + place.inkRight) / 2 * emSize
  let baseline = centreY + (place.inkTop + place.inkBottom) / 2 * emSize
  let unit = emSize / glyph.pixels
  let destination = bumpy.rect(
    round((originX + glyph.left * unit) * scale) / scale,
    round((baseline - glyph.top * unit) * scale) / scale,
    glyph.region.w * unit, glyph.region.h * unit)
  font.blitGlyph(artist, glyph, destination, ink)

proc drawIcon*(font: WidgetFont; artist: Artist2D; glyph: IconGlyph;
               bounds: bumpy.Rect; ink: chroma.Color) =
  font.drawIcon(artist, Rune(glyph), bounds, ink)
