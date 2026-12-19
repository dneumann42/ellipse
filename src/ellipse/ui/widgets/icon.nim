import std/hashes
import ./context

widget Icon(glyph: IconGlyph, size = 16'f32,
            muted = false) -> WidgetNode {.category = "display", Region.}:
  ## inside a text label? use iconText(glyph) instead
  let ink = if muted: theme.muted else: theme.text
  let font = currentUi().font
  let command = CustomDraw(
    signature: hash((Rune(glyph), ink.r, ink.g, ink.b, ink.a)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      font.drawIcon(artist, glyph, bounds, ink))
  box(WidgetId(), width = px(size), height = px(size), shrink = 0):
    command

widget IconButton(glyph: IconGlyph, selected = false,
                  enabled = true, width = px(controlHeight), height = px(controlHeight),
                  padding = 7'f32, flat = false) -> WidgetNode {.category = "controls", Focusable, Interactive, Region.}:
  ## needs .tip(...) for an accessible name
  let bg = controlFill(id, selected, flat)
  let ink = if interaction.disabled: theme.muted
            elif selected and flat: theme.accent
            elif selected: theme.onAccent
            elif flat and not interaction.hovered: theme.muted
            else: theme.text
  let font = currentUi().font
  let command = CustomDraw(
    signature: hash((Rune(glyph), ink.r, ink.g, ink.b, ink.a, selected,
      enabled, padding)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      let inner = bumpy.rect(bounds.x + padding, bounds.y + padding,
        max(bounds.w - 2 * padding, 0'f32),
        max(bounds.h - 2 * padding, 0'f32))
      font.drawIcon(artist, glyph, inner, ink))
  box(id, id = id, width = width, height = height, shrink = 0):
    fill(bg)
    if not flat or interaction.focused:
      outline(controlBorder(id))
    command
