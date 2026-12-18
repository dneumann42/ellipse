## Draw coords are widget-box relative: fractions of the box + pixel offsets.

import std/[hashes, math, tables]
import bumpy
import ./state
import ./builders
import ../../ui/widgets

proc ellipse_texture_load*(app: pointer; path: cstring): pointer {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    if h.headless:
      raise newException(ValueError, "ellipse: textures need a windowed app")
    let tex = h.app.artist2D.loadTexture(cs(path))
    inc s.nextTexture
    s.textures[s.nextTexture] = tex
    result = cast[pointer](s.nextTexture)

proc ellipse_texture_free*(app: pointer; handle: pointer) {.exportc, dynlib.} =
  guarded(app):
    stateOf(hostOf(app)).textures.del(cast[int](handle))

proc abiArea(x: cfloat; y: cfloat; w: cfloat; ht: cfloat;
             ox: cfloat; oy: cfloat; ow: cfloat; oh: cfloat): DrawArea =
  DrawArea(x: float32(x), y: float32(y), width: float32(w),
    height: float32(ht), offsetX: float32(ox), offsetY: float32(oy),
    offsetWidth: float32(ow), offsetHeight: float32(oh))

proc drawCmd(h: OwlHost; key: string; cmd: sink DrawCommand) =
  checkBuild(h)
  h.ui.gui.paint(widgetId(key), cmd)

proc ellipse_draw_fill*(app: pointer; key: cstring; packed: uint32;
                        radius: cfloat;
                        ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                        aox: cfloat; aoy: cfloat; aow: cfloat;
                        aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.drawCmd(cs(key), fill(packedColor(packed), float32(radius),
      abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_rect*(app: pointer; key: cstring; packed: uint32;
                        ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                        aox: cfloat; aoy: cfloat; aow: cfloat;
                        aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.drawCmd(cs(key), PaintRect(fill: packedColor(packed),
      area: abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_outline*(app: pointer; key: cstring; packed: uint32;
                           thickness: cfloat; radius: cfloat;
                           ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                           aox: cfloat; aoy: cfloat; aow: cfloat;
                           aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.drawCmd(cs(key), OutlineRoundedRect(
      roundedStroke: packedColor(packed), cornerRadius: float32(radius),
      roundedThickness: float32(thickness),
      area: abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_ellipse*(app: pointer; key: cstring; packed: uint32;
                           thickness: cfloat; filled: cint;
                           ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                           aox: cfloat; aoy: cfloat; aow: cfloat;
                           aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let area = abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)
    let cmd = if filled != 0:
                PaintEllipse(fill: packedColor(packed), area: area)
              else:
                OutlineEllipse(stroke: packedColor(packed),
                  thickness: float32(thickness), area: area)
    h.drawCmd(cs(key), cmd)

proc ellipse_draw_arc*(app: pointer; key: cstring; packed: uint32;
                       startAngle: cfloat; sweepAngle: cfloat;
                       thickness: cfloat; filled: cint;
                       ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                       aox: cfloat; aoy: cfloat; aow: cfloat;
                       aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let area = abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)
    let cmd = if filled != 0:
                PaintArc(arcFill: packedColor(packed),
                  startAngle: float32(startAngle),
                  sweepAngle: float32(sweepAngle), area: area)
              else:
                OutlineArc(arcStroke: packedColor(packed),
                  strokeStart: float32(startAngle),
                  strokeSweep: float32(sweepAngle),
                  arcThickness: float32(thickness), area: area)
    h.drawCmd(cs(key), cmd)

proc ellipse_draw_line*(app: pointer; key: cstring; packed: uint32;
                        thickness: cfloat;
                        x1: cfloat; y1: cfloat; x2: cfloat; y2: cfloat;
                        ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                        aox: cfloat; aoy: cfloat; aow: cfloat;
                        aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.drawCmd(cs(key), PaintLine(
      lineFrom: vec2(float32(x1), float32(y1)),
      lineTo: vec2(float32(x2), float32(y2)),
      lineColor: packedColor(packed), lineThickness: float32(thickness),
      area: abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_triangle*(app: pointer; key: cstring; packed: uint32;
                            thickness: cfloat; filled: cint;
                            x1: cfloat; y1: cfloat; x2: cfloat; y2: cfloat;
                            x3: cfloat; y3: cfloat;
                            ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                            aox: cfloat; aoy: cfloat; aow: cfloat;
                            aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let area = abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)
    let corners: array[3, Vec2] = [vec2(float32(x1), float32(y1)),
      vec2(float32(x2), float32(y2)), vec2(float32(x3), float32(y3))]
    let cmd = if filled != 0:
                PaintTriangle(corners: corners,
                  triangleColor: packedColor(packed), area: area)
              else:
                OutlineTriangle(corners: corners,
                  triangleColor: packedColor(packed),
                  triangleThickness: float32(thickness), area: area)
    h.drawCmd(cs(key), cmd)

proc ellipse_draw_polygon*(app: pointer; key: cstring; packed: uint32;
                           thickness: cfloat; filled: cint;
                           pointsB: pointer;
                           ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                           aox: cfloat; aoy: cfloat; aow: cfloat;
                           aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let area = abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)
    let pts = h.pointsOf(pointsB)
    let cmd = if filled != 0:
                PaintPolygon(points: pts, pathColor: packedColor(packed),
                  area: area)
              else:
                OutlinePolygon(points: pts, pathColor: packedColor(packed),
                  pathThickness: float32(thickness), area: area)
    h.drawCmd(cs(key), cmd)

proc ellipse_draw_shadow*(app: pointer; key: cstring; packed: uint32;
                          radius: cfloat; blur: cfloat;
                          offsetX: cfloat; offsetY: cfloat;
                          ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                          aox: cfloat; aoy: cfloat; aow: cfloat;
                          aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    h.drawCmd(cs(key), PaintRoundedShadow(shadowFill: packedColor(packed),
      shadowRadius: float32(radius), shadowBlur: float32(blur),
      shadowOffset: vec2(float32(offsetX), float32(offsetY)),
      area: abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_text*(app: pointer; key: cstring; text: cstring;
                        size: cfloat; packed: uint32;
                        ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                        aox: cfloat; aoy: cfloat; aow: cfloat;
                        aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    h.ui.gui.paint(widgetId(cs(key)),
      h.ui.textPaint(cs(text), float32(size), packedColor(packed),
        abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_texture*(app: pointer; key: cstring; texHandle: pointer;
                           ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                           aox: cfloat; aoy: cfloat; aow: cfloat;
                           aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    let s = stateOf(h)
    let tex = s.textures.getOrDefault(cast[int](texHandle))
    if tex.isNil:
      raise newException(ValueError, "ellipse: bad texture handle")
    h.drawCmd(cs(key), BlitTexture(texture: tex,
      area: abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh)))

proc ellipse_draw_icon*(app: pointer; key: cstring; codepoint: cint;
                        packed: uint32;
                        ax: cfloat; ay: cfloat; aw: cfloat; ah: cfloat;
                        aox: cfloat; aoy: cfloat; aow: cfloat;
                        aoh: cfloat) {.exportc, dynlib.} =
  guarded(app):
    let h = hostOf(app)
    checkBuild(h)
    let ink = packedColor(packed)
    let font = h.ui.font
    let glyph = IconGlyph(Rune(uint32(codepoint)))
    let cmd = CustomDraw(
      area: abiArea(ax, ay, aw, ah, aox, aoy, aow, aoh),
      signature: hash((Rune(glyph), ink.r, ink.g, ink.b, ink.a)),
      paint: proc(artist: Artist2D; bounds: bumpy.Rect;
                 options: DrawOptions) =
        font.drawIcon(artist, glyph, bounds, ink))
    h.ui.gui.paint(widgetId(cs(key)), cmd)
