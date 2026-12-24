## Icon-font support: a vendored icon face (Lucide) in the WidgetFont
## stack. Private Use Area codepoints resolve to icon faces ahead of
## text faces, named constants match the vendored font, inline text
## measures icons, and drawIcon fits ink without an artist here (the
## fitted render itself is covered in testArtist2d).

import std/[math, os, unicode, unittest]
import bumpy, chroma
import ellipse/resources
import ellipse/ui/widgets

let fontDir = currentSourcePath().parentDir.parentDir / "assets" / "fonts"

proc stack(withIcons: bool): WidgetFont =
  let primary = readFile(fontDir / "inter" / "Inter-Regular.ttf")
  let symbols = readFile(fontDir / "dejavu" / "DejaVuSans-Symbols.ttf")
  if withIcons:
    let icons = readFile(fontDir / "lucide" / "lucide.ttf")
    result = loadWidgetFontData(nil, primary,
      fallbacks = [symbols], icons = [icons])
  else:
    result = loadWidgetFontData(nil, primary, fallbacks = [symbols])

suite "vendored Lucide icons":
  test "every generated constant exists in the vendored font":
    let font = stack(true)
    defer: font.close()
    check AllIcons.len > 1500
    for entry in AllIcons:
      check font.hasGlyph(entry.glyph)

  test "nomicon toolbar icons by name":
    check iconByName("mouse-pointer") == IconMousePointer
    check iconByName("pentagon") == IconPentagon
    check iconByName("rectangle-horizontal") == IconRectangleHorizontal
    check iconByName("hexagon") == IconHexagon
    check iconByName("box") == IconBox
    check iconByName("door-open") == IconDoorOpen
    check iconByName("undo") == IconUndo
    check iconByName("redo") == IconRedo
    check iconByName("save") == IconSave
    check iconByName("maximize") == IconMaximize
    check iconByName("grid-3x3") == IconGrid3x3
    check iconByName("octagon") == IconOctagon
    check iconByName("shapes") == IconShapes
    check iconByName("layers") == IconLayers
    check hasIcon("mouse-pointer")
    check not hasIcon("no-such-icon")
    check Rune(iconByName("no-such-icon")) == Rune(0)

suite "PUA resolution":
  test "icon faces win PUA codepoints text fonts also carry":
    # Inter parks alternate glyphs in PUA; mouse-pointer, redo and
    # save collide with Lucide codepoints there. Without an icon
    # face they resolve to Inter (face 0), with one they must not.
    let icons = stack(true)
    defer: icons.close()
    let plain = stack(false)
    defer: plain.close()
    for glyph in [IconMousePointer, IconRedo, IconSave]:
      check plain.faceOf(Rune(glyph)) == 0
      check icons.faceOf(Rune(glyph)) == 1

  test "non-PUA codepoints keep stack order":
    let font = stack(true)
    defer: font.close()
    check font.faceOf(Rune('A')) == 0
    # U+2699 gear: absent from Inter, present in DejaVu Symbols.
    check font.faceOf(Rune(0x2699)) == 2
    let plain = loadWidgetFontData(nil,
      readFile(fontDir / "inter" / "Inter-Regular.ttf"))
    defer: plain.close()
    check plain.faceOf(Rune(0x2699)) == -1
    check not plain.hasGlyph(IconSave) or plain.faceOf(Rune(IconSave)) == 0

  test "isPrivateUse boundaries":
    check isPrivateUse(Rune(0xE000))
    check isPrivateUse(Rune(0xF8FF))
    check not isPrivateUse(Rune(0xF900))
    check isPrivateUse(Rune(0xF0000))
    check isPrivateUse(Rune(0x10FFFD))
    check not isPrivateUse(Rune('A'))
    check not isPrivateUse(Rune(0xFFFD))

  test "unknown codepoints report no glyph":
    let font = stack(true)
    defer: font.close()
    check not font.hasGlyph(Rune(0x10FFFD))
    check font.faceOf(Rune(0x10FFFD)) == -1
    check not font.glyphInkBox(Rune(0x10FFFD)).found

suite "icon metrics and inline text":
  test "ink boxes are em-relative and font-true":
    let font = stack(true)
    defer: font.close()
    let pointer = font.glyphInkBox(IconMousePointer)
    check pointer.found
    check abs(pointer.advance - 1.0'f32) < 0.01'f32
    check abs((pointer.right - pointer.left) - 0.794'f32) < 0.03'f32
    check abs((pointer.top - pointer.bottom) - 0.795'f32) < 0.03'f32
    let rect = font.glyphInkBox(IconRectangleHorizontal)
    check rect.right - rect.left > rect.top - rect.bottom

  test "icons embed in text and measure one em":
    let font = stack(true)
    defer: font.close()
    var runes: seq[Rune]
    for ch in IconText(IconSave).runes: runes.add ch
    check runes == @[Rune(0xE150)]
    let mixed = "Save " & IconSave & "!"
    var last = Rune(0)
    for ch in mixed.runes: last = ch
    check last == Rune('!')
    let withIcon = font.textWidth(mixed, 16)
    let without = font.textWidth("Save !", 16)
    check abs((withIcon - without) - 16'f32) < 0.05'f32

  test "drawIcon without an artist is a no-op":
    let font = stack(true)
    defer: font.close()
    font.drawIcon(nil, IconSave, rect(0, 0, 32, 32), color(1, 1, 1))
    font.drawIcon(nil, Rune(0x10FFFD), rect(0, 0, 32, 32), color(1, 1, 1))

suite "resource packs":
  test "addWidgetFont spells fallback and icon params":
    var pack = resourcePack("fonts")
    pack.addWidgetFont("ui", "inter.ttf",
      fallbacks = ["symbols.ttf"], icons = ["lucide.ttf", "extra.ttf"])
    check pack.specs.len == 1
    check pack.specs[0].params ==
      "fallback=symbols.ttf;icon=lucide.ttf;icon=extra.ttf"
