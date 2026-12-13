import std/hashes
import ./context

widget Icon(ui: var WidgetUi, glyph: IconGlyph, size = 20'f32,
            muted = false) -> WidgetNode:
  ## One icon fitted into a size-by-size box, centred. For icons
  ## inside a text label use iconText(glyph) in the label instead.
  let ink = if muted: ui.theme.muted else: ui.theme.text
  let font = ui.font
  let command = CustomDraw(
    signature: hash((Rune(glyph), ink.r, ink.g, ink.b, ink.a)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      font.drawIcon(artist, glyph, bounds, ink))
  ui.gui.build:
    box(WidgetId(), width = px(size), height = px(size), shrink = 0):
      command

widget IconButton(ui: var WidgetUi, glyph: IconGlyph, selected = false,
                  enabled = true, width = px(36), height = px(32),
                  padding = 6'f32) -> WidgetNode {.Focusable, Interactive.}:
  ## Icon-only button like Button(label), with the icon fitted into
  ## the padded interior. Pair with .tip(...) for an accessible name.
  let bg = ui.controlFill(id, selected)
  let ink = if not enabled: ui.theme.muted
            elif selected: ui.theme.onAccent else: ui.theme.text
  let font = ui.font
  let command = CustomDraw(
    signature: hash((Rune(glyph), ink.r, ink.g, ink.b, ink.a, selected,
      enabled, padding)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      let inner = bumpy.rect(bounds.x + padding, bounds.y + padding,
        max(bounds.w - 2 * padding, 0'f32),
        max(bounds.h - 2 * padding, 0'f32))
      font.drawIcon(artist, glyph, inner, ink))
  ui.gui.build:
    box(id, id = id, width = width, height = height, shrink = 0):
      fill(bg)
      outline(ui.controlBorder(id))
      command
