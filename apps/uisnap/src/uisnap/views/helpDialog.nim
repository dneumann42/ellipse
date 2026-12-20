## help dialog: Keyboard Shortcuts / About, opened from the toolbar
## Help menu. Modal pattern mirrors ProjectDialog (closing latch).

import ellipse/ui/widgets
import ../model/types

widget HelpDialog(st: var EditorUiState) -> WidgetNode {.Region.}:
  watches st.helpKind
  let kind = st.helpKind.value
  if kind != 0:
    st.helpLastKind = kind
    st.helpDialogShown = true
  if not st.helpDialogShown:
    return WidgetNode()
  ## watched value cleared, exit fade still running: keep rendering
  ## the dialog with closing = true until Modal reports DialogClosed
  let closing = kind == 0
  let shownKind = if closing: st.helpLastKind else: kind
  var title = "About UISnap"
  var body: seq[WidgetNode]
  if shownKind == 1:
    title = "Keyboard Shortcuts"
    body = @[
      Label("Menus: click a menu title, or focus it and press Enter, Space, or Down."),
      Label("With a menu open: Up/Down move, Enter picks, Escape closes, Left/Right switch menus."),
      Label("Dialogs: Escape or a click outside dismisses; Enter confirms while a project-dialog field is focused."),
      Label("New, Open, and Save live in the File menu (no keyboard shortcuts yet).")]
  else:
    body = @[
      Label("uisnap 0.1.0"),
      Label("Visual builder for Nim UI code in the Ellipse widget DSL."),
      Label("Snap widgets together on a live canvas; uisnap edits the project's .nim source underneath.")]
  var okHit = false
  var dismissReason = ""
  var gone = false
  let okBtn = Button(widgetId("uisnap/help-ok"), "OK", selected = true):
    event Pressed:
      okHit = true
  handleEvents:
    event DialogDismissed(e):
      dismissReason = e.reason
    event DialogClosed:
      gone = true
    discard Modal("uisnap/help-dialog", title, body, [okBtn],
      width = 520'f32,
      header = DialogHeader(enabled: true, draggable: true,
        closeButton: true),
      closing = closing)
  if gone:
    st.helpDialogShown = false
  elif okHit or dismissReason.len > 0:
    if not closing:
      st.helpKind := 0
  WidgetNode()
