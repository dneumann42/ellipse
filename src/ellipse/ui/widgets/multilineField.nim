import ./[context, editing]

widget MultilineField(ui: var WidgetUi, value: var string, placeholder = "",
                                width = 300'f32, rows = 3, maxLines = 6,
                                grow = 0'f32) -> WidgetNode {.Focusable.}:
  emits TextChanged
  emits TextCommitted
  let edit = ui.editField(id, value, true)
  if edit.changed: emit TextChanged(id: id, text: value)
  if edit.committed: emit TextCommitted(id: id, text: value)
  ui.fieldNode(id, value, placeholder, width, max(1, rows), max(rows, maxLines),
               grow)
