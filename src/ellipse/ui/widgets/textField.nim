import ./[context, editing]

widget focusable TextField(ui: var WidgetUi, value: var string, placeholder = "",
                           width = 300'f32) -> WidgetNode:
  emits TextChanged
  emits TextCommitted
  let edit = ui.editField(id, value, false)
  if edit.changed: emit TextChanged(id: id, text: value)
  if edit.committed: emit TextCommitted(id: id, text: value)
  ui.fieldNode(id, value, placeholder, width, 1, 1)
