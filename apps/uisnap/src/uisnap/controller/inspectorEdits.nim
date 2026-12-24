import ellipse/ui/widgets
import ../model/[debounce, editing, types]

const InspectorIdleNs = 500_000_000'i64

proc flushInspectorEdits*(m: var EditorModel; ui: var EditorUiState) =
  ui.editWakeAt = 0
  applyInspectorEdits(m, ui, ui.pendingEdits.take())

proc pollInspectorEdits*(m: var EditorModel; ui: var EditorUiState;
                         gui: var Gui; now: int64) =
  let due = ui.pendingEdits.deadline
  if due > 0:
    if now >= due:
      flushInspectorEdits(m, ui)
    elif due != ui.editWakeAt:
      ui.editWakeAt = due
      gui.runtime.wakeAt(due)

template debouncedField*(ui: var EditorUiState; cell, key, v, body: untyped): untyped =
  block:
    let before = cell.value
    let node = cell.bound(v, body)
    let after = cell.value
    if before != after:
      ui.pendingEdits.record(key, $before, $after, frameTime(), InspectorIdleNs)
      if ui.pendingEdits.deadline > 0:
        # The update hook schedules the wake on the app, so closing a
        # tab or undocking the inspector cannot cancel the batch.
        requestFrame()
    node
