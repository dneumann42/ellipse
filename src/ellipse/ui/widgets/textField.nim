import ./[context, editing]

widget TextField(value: var string, placeholder = "",
                           width = 300'f32) -> WidgetNode {.category = "input", Focusable, Region.}:
  emits TextChanged
  emits TextCommitted
  let edit = editField(id, value, false)
  if edit.changed: emit TextChanged(id: id, text: value)
  if edit.committed: emit TextCommitted(id: id, text: value)
  fieldNode(id, value, placeholder, width, 1, 1)
