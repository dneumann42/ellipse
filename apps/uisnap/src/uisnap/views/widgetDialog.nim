## create-widget dialog: name field with live validation, then a
## skeleton definition is appended to the active document (see
## editing.createWidgetDef) and its Source tab opens in code-form.

import std/sequtils
import std/strutils
import ellipse/ui/widgets
import ../model/types
import ../model/widgetDef

widget CreateWidgetDialog(m: var EditorModel,
                          st: var EditorUiState) -> WidgetNode {.Region.}:
  emits WidgetCreateRequested(name: string)
  watches m.version, st.showWidgetForm, st.newWidgetName
  let openNow = st.showWidgetForm.value
  let focusId = widgetId("uisnap/new-widget-name")
  if openNow and not st.widgetFormShown:
    setFocus(focusId)
  if openNow:
    st.widgetFormShown = true
  if not st.widgetFormShown:
    return WidgetNode()
  let closing = not openNow
  var body, footer: seq[WidgetNode]
  var createHit, cancelHit = false
  var dismissReason = ""
  var gone = false
  let nameF = st.newWidgetName.bound(v):
    TextField(focusId, v, "MyWidget", width = 260)
  body.add Labeled("Widget name", nameF)
  let nm = st.newWidgetName.value.strip()
  var valid = false
  if nm.len > 0:
    let (_, err) = makeWidgetDef(nm)
    if err.len > 0:
      body.add Label("Must be a plain identifier, e.g. FancyCard.",
        size = 13, muted = true, height = 20)
    elif nm in m.projectWidgets:
      body.add Label("A widget named " & nm &
        " already exists in this project.", size = 13, muted = true,
        height = 20)
    else:
      valid = true
      body.add Label("Creates widget " & nm &
        "(title: string) -> WidgetNode {.Region.} in this file.",
        size = 13, muted = true, height = 20)
  let cancelBtn = Button(widgetId("uisnap/newwidget-cancel"), "Cancel"):
    event Pressed:
      cancelHit = true
  footer.add cancelBtn
  let createBtn = Button(widgetId("uisnap/newwidget-create"),
    "Create widget", selected = true, enabled = valid):
    event Pressed:
      createHit = true
  footer.add createBtn
  let enterHit = input.hasKey(Enter) and focused(focusId)
  handleEvents:
    event DialogDismissed(e):
      dismissReason = e.reason
    event DialogClosed:
      gone = true
    discard Modal("uisnap/widget-dialog", "New widget", body, footer,
      width = 440'f32,
      header = DialogHeader(enabled: true, draggable: true,
        closeButton: true),
      closing = closing)
  if gone:
    st.widgetFormShown = false
  elif closing:
    discard
  else:
    if createHit or (enterHit and valid):
      emit WidgetCreateRequested(name: nm)
    elif cancelHit or dismissReason.len > 0:
      st.showWidgetForm := false
  WidgetNode()
