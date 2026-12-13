# Lucide icon font (vendored)

Vendored copy of the Lucide icon font, used by ellipse as its default
icon face. Icons render anywhere a WidgetFont draws text: inline in
labels/buttons via their Private Use Area codepoints (named constants
in src/ellipse/ui/widgets/icons.nim), or fitted to a box with
WidgetFont.drawIcon / the Icon and IconButton widgets.

## Provenance

- Files: lucide.ttf, generated from the lucide-static npm package,
  version 0.469.0 (font/lucide.ttf).
- Source: https://cdn.jsdelivr.net/npm/lucide-static@0.469.0/font/lucide.ttf
- SHA-256 of lucide.ttf:
  b2fe660e3490519f9095abcbd3e3f1b0de4cf7e1139072b25eeaf4648ee8f073
- License: ISC (see LICENSE in this directory). Portions derived
  from Feather are MIT licensed, as noted in the ISC text. The ISC
  license permits use, copying, modification and distribution for any
  purpose provided the copyright and permission notices are included,
  which the vendored LICENSE satisfies for redistributions of
  ellipse (LGPL) and applications built on it, commercial or not.

## Updating

1. Download lucide.ttf and lucide.css from the same new
   lucide-static release.
2. Replace lucide.ttf and record its new SHA-256 above.
3. Regenerate the named constants:

   python3 generate_icons.py <path-to-lucide.css> ../../src/ellipse/ui/widgets/icons.nim

4. Run the icon-font test (nimble iconFontTest); it asserts every
   generated codepoint exists in the vendored font, so a font/table
   mismatch fails instead of drawing wrong glyphs.
