import ./context

widget TextLink(ui: var WidgetUi, label: string) -> WidgetNode {.Focusable, Interactive.}:
  ui.gui.build:
    box(id, id = id, width = px(ui.font.textWidth(label, 16) + 20), height = 34'px):
      ui.textPaint(label, 16, ui.theme.accent)
      if focused(id):
        outline(ui.theme.accent)
