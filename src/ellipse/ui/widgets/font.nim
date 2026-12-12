import std/[math, tables, unicode]
import sdl3
import bumpy, chroma
import ../../drawing/artist2d

when defined(windows):
  const ttfLibrary = "SDL3_ttf.dll"
elif defined(macosx):
  const ttfLibrary = "libSDL3_ttf.dylib"
else:
  const ttfLibrary = "libSDL3_ttf.so(|.0)"

type TtfFont = distinct pointer

{.push cdecl, dynlib: ttfLibrary.}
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
  referencePixels = 512'f32
  hintingLight = 1'i32
  hintingNone = 3'i32
  pageSize = 1024
  replacement = Rune(0xFFFD)

type
  FontFace = ref object
    data: string
    metrics, raster: TtfFont
    rasterSize: float32
    ascent, descent: float32

  Placement = object
    face: int
    advance: float32
    found: bool

  GlyphKey = tuple[ch: Rune, pixels: int32]

  Glyph = object
    page: int
    region: bumpy.Rect
    left, top: float32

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
    kerning: Table[(Rune, Rune), float32]
    flushes*: int
    pendingScratch: seq[tuple[glyph: Glyph, x: float32]]
    runesScratch: seq[Rune]

proc openFace(data: string): FontFace =
  if data.len == 0: raise newException(ValueError, "Widget font data is empty")
  if not initTtf(): failSDL("Initialize SDL_ttf")
  result = FontFace(data: data)
  for which in 0 .. 1:
    let source = ioFromConstMem(result.data.cstring, result.data.len.csize_t)
    if source == nil: failSDL("Open widget font data")
    let font = openFontIO(source, true, referencePixels)
    if pointer(font) == nil: failSDL("Read widget font")
    if which == 0:
      setFontHinting(font, hintingNone)
      result.metrics = font
    else:
      setFontHinting(font, hintingLight)
      result.raster = font
      result.rasterSize = referencePixels
  result.ascent = fontAscent(result.metrics).float32 / referencePixels
  result.descent = -fontDescent(result.metrics).float32 / referencePixels

proc addFallback*(font: WidgetFont; data: string) =
  font.faces.add openFace(data)
  font.placements.clear()
  font.kerning.clear()

proc loadWidgetFontData*(artist: Artist2D; data: string;
                         fallbacks: openArray[string] = []): WidgetFont =
  result = WidgetFont(owner: artist)
  result.faces.add openFace(data)
  for extra in fallbacks: result.addFallback(extra)

proc loadWidgetFont*(artist: Artist2D; path: string;
                     fallbacks: openArray[string] = []): WidgetFont =
  artist.loadWidgetFontData(readFile(path), fallbacks)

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

proc placement(font: WidgetFont; ch: Rune): Placement =
  if ch in font.placements: return font.placements[ch]
  for index, face in font.faces:
    if fontHasGlyph(face.metrics, uint32(ch)):
      var minX, maxX, minY, maxY, advance: cint
      if glyphMetrics(face.metrics, uint32(ch), minX, maxX, minY, maxY, advance):
        result = Placement(face: index, advance: advance.float32 / referencePixels,
          found: true)
        break
  if not result.found and ch != replacement and ch != Rune('?'):
    let fallback = if font.placement(replacement).found: replacement else: Rune('?')
    result = font.placement(fallback)
    result.found = false
  font.placements[ch] = result

proc shown(font: WidgetFont; ch: Rune): Rune =
  if font.placement(ch).found: ch
  elif font.placement(replacement).found: replacement
  else: Rune('?')

proc kern(font: WidgetFont; previous, ch: Rune): float32 =
  let key = (previous, ch)
  if key in font.kerning: return font.kerning[key]
  let a = font.placement(previous)
  let b = font.placement(ch)
  if a.found and b.found and a.face == b.face:
    var amount: cint
    if glyphKerning(font.faces[a.face].metrics, uint32(previous), uint32(ch), amount):
      result = amount.float32 / referencePixels
  font.kerning[key] = result

proc ascent*(font: WidgetFont; size: float32): float32 =
  if font == nil or font.faces.len == 0: return
  font.faces[0].ascent * size

proc lineHeight*(font: WidgetFont; size: float32): float32 =
  if font == nil or font.faces.len == 0: return size
  (font.faces[0].ascent + font.faces[0].descent) * size

proc textWidthRunes*(font: WidgetFont; chars: openArray[Rune]; size: float32): float32 =
  if font == nil or font.faces.len == 0: return
  var previous = Rune(0)
  var first = true
  for raw in chars:
    let ch = font.shown(raw)
    if not first: result += font.kern(previous, ch)
    result += font.placement(ch).advance
    previous = ch
    first = false
  result *= size

proc textWidth*(font: WidgetFont; text: string; size: float32): float32 =
  if font == nil or font.faces.len == 0: return
  var previous = Rune(0)
  var first = true
  for raw in text.runes:
    let ch = font.shown(raw)
    if not first: result += font.kern(previous, ch)
    result += font.placement(ch).advance
    previous = ch
    first = false
  result *= size

proc reserve(font: WidgetFont; width, height: int): tuple[page, x, y: int] =
  if width + 2 > pageSize or height + 2 > pageSize: return (-1, 0, 0)
  for attempt in 0 .. 1:
    if font.pages.len > 0:
      let index = font.pages.high
      template page: untyped = font.pages[index]
      if page.cursorX + width + 2 > pageSize:
        page.cursorX = 0
        page.cursorY += page.shelf
        page.shelf = 0
      if page.cursorY + height + 2 <= pageSize:
        result = (index, page.cursorX + 1, page.cursorY + 1)
        page.cursorX += width + 2
        page.shelf = max(page.shelf, height + 2)
        return
    font.pages.add AtlasPage(pixels: newSeq[ColorRGBA](pageSize * pageSize),
      dirty: (pageSize, pageSize, 0, 0))
  (-1, 0, 0)

proc rasterize(font: WidgetFont; ch: Rune; pixels: float32): Glyph =
  result.page = -1
  let place = font.placement(ch)
  let face = font.faces[place.face]
  if face.rasterSize != pixels:
    if not setFontSize(face.raster, pixels): return
    face.rasterSize = pixels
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
    let destRow = (spot.y + row) * pageSize + spot.x
    for col in 0 ..< width:
      page.pixels[destRow + col] = ColorRGBA(r: 255, g: 255, b: 255,
        a: source[sourceRow + col].a)
  page.dirty = (min(page.dirty.x0, spot.x), min(page.dirty.y0, spot.y),
    max(page.dirty.x1, spot.x + width), max(page.dirty.y1, spot.y + height))
  result = Glyph(page: spot.page,
    region: bumpy.rect(spot.x.float32, spot.y.float32, width.float32, height.float32),
    left: minX.float32, top: maxY.float32)

proc glyph(font: WidgetFont; ch: Rune; pixels: float32): Glyph =
  let key: GlyphKey = (ch, int32(round(pixels * 4)))
  if key in font.glyphs: return font.glyphs[key]
  result = font.rasterize(ch, key.pixels.float32 / 4)
  font.glyphs[key] = result

proc flush(font: WidgetFont; artist: Artist2D) =
  for page in font.pages.mitems:
    if page.dirty.x1 <= page.dirty.x0: continue
    inc font.flushes
    if page.texture == nil:
      page.texture = artist.createTexture(pageSize, pageSize, page.pixels)
    else:
      artist.updateTexture(page.texture, (page.dirty.x0, page.dirty.y0,
        page.dirty.x1 - page.dirty.x0, page.dirty.y1 - page.dirty.y0), page.pixels)
    page.dirty = (pageSize, pageSize, 0, 0)

proc drawWidgetRunes*(font: WidgetFont; artist: Artist2D; chars: openArray[Rune];
                     bounds: bumpy.Rect; size: float32; ink: chroma.Color) =
  if font == nil or font.faces.len == 0 or size <= 0 or artist == nil: return
  if font.owner != artist:
    font.owner = artist
    font.pages.setLen(0)
    font.glyphs.clear()
  let scale = max(artist.pixelScale(), 0.25'f32)
  let pixels = size * scale
  let options = DrawOptions(tint: some(ink))
  let height = font.lineHeight(size)
  let baseline = round((bounds.y + (bounds.h - height) / 2 + font.ascent(size)) * scale)
  let edge = bounds.x + bounds.w + 0.5
  font.pendingScratch.setLen(0)
  template pending: untyped = font.pendingScratch
  var pen = bounds.x
  var previous = Rune(0)
  var first = true
  for raw in chars:
    let ch = font.shown(raw)
    if not first: pen += font.kern(previous, ch) * size
    let advance = font.placement(ch).advance * size
    if pen + advance > edge: break
    pending.add (font.glyph(ch, pixels), pen)
    pen += advance
    previous = ch
    first = false
  font.flush(artist)
  for entry in pending:
    let glyph = entry.glyph
    if glyph.page < 0 or font.pages[glyph.page].texture == nil: continue
    let x = round(entry.x * scale) + glyph.left
    let y = baseline - glyph.top
    let destination = bumpy.rect(x / scale, y / scale,
      glyph.region.w / scale, glyph.region.h / scale)
    artist.draw(font.pages[glyph.page].texture.sprite(glyph.region), destination, options)

proc drawWidgetText*(font: WidgetFont; artist: Artist2D; text: string;
                     bounds: bumpy.Rect; size: float32; ink: chroma.Color) =
  if font == nil: return
  font.runesScratch.setLen(0)
  for raw in text.runes:
    font.runesScratch.add raw
  font.drawWidgetRunes(artist, font.runesScratch, bounds, size, ink)
