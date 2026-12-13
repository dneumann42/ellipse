import std/[hashes, math, tables, unicode]
export Rune  ## IconGlyph consumers need the Rune type.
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
  FontFaceRole* = enum
    FaceText, ## Ordinary text face: shaped left-to-right with the stack.
    FaceIcon  ## Icon face: glyphs live in the Private Use Area and win
              ## over text faces there (text fonts park unrelated
              ## alternates in PUA - Inter carries 745 - which would
              ## otherwise shadow icon codepoints silently).

  IconGlyph* = distinct Rune
    ## A glyph addressed by codepoint, usually in the Private Use Area
    ## (see icons.nim for the vendored Lucide set). Convert with
    ## Rune(glyph); embed in text with iconText() or &.

  GlyphInkBox* = object
    ## Ink bounds of one glyph in em units relative to its origin:
    ## left/right from the pen position, top/bottom from the baseline
    ## (bottom is negative below the baseline). advance is the full
    ## pen advance in em units.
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
      ## Whole-pixel ppem the glyph was rasterised at. Drawing maps the
      ## bitmap back through pixels/size for the size being drawn (the
      ## same bitmap can serve two sizes that round to one ppem), so
      ## texels land 1:1 on device pixels whenever the pass scale
      ## matches the rasterisation scale.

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

proc openFace(data: string; role = FaceText): FontFace =
  if data.len == 0: raise newException(ValueError, "Widget font data is empty")
  if not initTtf(): failSDL("Initialize SDL_ttf")
  result = FontFace(data: data, role: role)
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

proc addFace(font: WidgetFont; data: string; role: FontFaceRole) =
  font.faces.add openFace(data, role)
  font.placements.clear()
  font.kerning.clear()

proc addFallback*(font: WidgetFont; data: string) =
  ## Append a text fallback face: used for codepoints the earlier
  ## faces lack (symbols, scripts), never overriding them.
  font.addFace(data, FaceText)

proc addIconFace*(font: WidgetFont; data: string) =
  ## Append an icon face. Its Private Use Area glyphs take precedence
  ## over every text face (see FaceIcon), so icon codepoints render
  ## as icons even when a text font also has glyphs there; codepoints
  ## the icon face lacks fall through to the text faces as usual.
  font.addFace(data, FaceIcon)

proc loadWidgetFontData*(artist: Artist2D; data: string;
                         fallbacks: openArray[string] = [];
                         icons: openArray[string] = []): WidgetFont =
  ## Stack order: primary text face, icon faces, then text fallbacks.
  ## PUA resolution still prefers icon faces wherever they sit.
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
  ## True for the Unicode Private Use Areas (BMP and both supplementary
  ## planes) where icon fonts place their glyphs.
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

func iconText*(glyph: IconGlyph): string =
  ## The glyph as a one-rune string, for embedding in labels:
  ## "Save " & iconSave. The icon joins the text run at the label's
  ## text size, one em wide in most icon fonts (Lucide included).
  $Rune(glyph)

proc `&`*(text: string; glyph: IconGlyph): string =
  text & iconText(glyph)

proc `&`*(glyph: IconGlyph; text: string): string =
  iconText(glyph) & text

proc placement(font: WidgetFont; ch: Rune): Placement =
  if ch in font.placements: return font.placements[ch]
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
        result = Placement(face: index, advance: advance.float32 / referencePixels,
          found: true,
          inkLeft: minX.float32 / referencePixels,
          inkRight: maxX.float32 / referencePixels,
          inkTop: maxY.float32 / referencePixels,
          inkBottom: minY.float32 / referencePixels)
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

proc hasGlyph*(font: WidgetFont; ch: Rune): bool =
  ## True when some face in the stack has this codepoint (icon faces
  ## win in the Private Use Area, as when drawing).
  font != nil and font.faces.len > 0 and font.placement(ch).found

proc hasGlyph*(font: WidgetFont; glyph: IconGlyph): bool =
  font.hasGlyph(Rune(glyph))

proc faceOf*(font: WidgetFont; ch: Rune): int =
  ## Index of the face that supplies this codepoint, or -1 when no
  ## face has it. Face 0 is the primary text face.
  if font == nil or font.faces.len == 0: return -1
  let place = font.placement(ch)
  if place.found: place.face else: -1

proc glyphInkBox*(font: WidgetFont; ch: Rune): GlyphInkBox =
  ## Ink bounds and advance of a glyph in em units, without drawing.
  ## found is false (bounds zero) when no face has the codepoint -
  ## the replacement glyph text drawing would show is not reported.
  if font == nil or font.faces.len == 0: return
  let place = font.placement(ch)
  if not place.found: return
  GlyphInkBox(left: place.inkLeft, right: place.inkRight,
    top: place.inkTop, bottom: place.inkBottom,
    advance: place.advance, found: true)

proc glyphInkBox*(font: WidgetFont; glyph: IconGlyph): GlyphInkBox =
  font.glyphInkBox(Rune(glyph))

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
    let destRow = (spot.y + row) * pageSize + spot.x
    for col in 0 ..< width:
      page.pixels[destRow + col] = ColorRGBA(r: 255, g: 255, b: 255,
        a: source[sourceRow + col].a)
  page.dirty = (min(page.dirty.x0, spot.x), min(page.dirty.y0, spot.y),
    max(page.dirty.x1, spot.x + width), max(page.dirty.y1, spot.y + height))
  result = Glyph(page: spot.page,
    region: bumpy.rect(spot.x.float32, spot.y.float32, width.float32, height.float32),
    left: minX.float32, top: maxY.float32)

proc glyph(font: WidgetFont; ch: Rune; size, scale: float32): Glyph =
  ## Rasterise at a whole device-pixel size: hinting is only defined on
  ## the pixel grid, and a fractional ppem both hints badly and resamples
  ## when drawn. The bitmap is drawn back at its own pixel size (see
  ## Glyph.pixels), which differs from the requested size by less than
  ## half a pixel.
  let pixels = max(1'i32, int32(round(size * scale)))
  let key: GlyphKey = (ch, pixels)
  if key in font.glyphs: return font.glyphs[key]
  result = font.rasterize(ch, pixels)
  if result.page >= 0:
    result.pixels = pixels.float32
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
  var previous = Rune(0)
  var first = true
  for raw in chars:
    let ch = font.shown(raw)
    if not first: pen += font.kern(previous, ch) * size
    let advance = font.placement(ch).advance * size
    if pen + advance > edge: break
    pending.add (font.glyph(ch, size, scale), pen)
    pen += advance
    previous = ch
    first = false
  font.flush(artist)
  for entry in pending:
    let glyph = entry.glyph
    if glyph.page < 0 or font.pages[glyph.page].texture == nil: continue
    # Map raster pixels to device pixels at the bitmap's own scale and
    # snap the origin to the device grid, so hinted stems sit on texel
    # centres and the linear sampler hands back the rasterised values
    # untouched instead of resampling them.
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
  ## Draw one glyph fitted into bounds: the ink box (not the em
  ## square) fills the bounds preserving aspect, centred on both
  ## axes, snapped to the device-pixel grid like text. Toolbar icons
  ## pass their padded button box; inline icons in text should use
  ## drawWidgetText instead, where they take the text size. A
  ## codepoint no face has draws the text replacement glyph, exactly
  ## as in a text run; check hasGlyph to test for icons up front.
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
