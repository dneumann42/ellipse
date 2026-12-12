import ./context

widget Section(ui: var WidgetUi, title: string, children: openArray[WidgetNode]) -> WidgetNode {.Container.}:
  let heading = ui.gui.build:
    box(WidgetId(), height = 38'px):
      fill(ui.theme.panel)
      ui.textPaint(title, 20, ui.theme.text)
  column([heading, column(children, gap = 9'px,
          padding = Insets(left: 10'px, right: 10'px, bottom: 10'px))], gap = 8'px)
