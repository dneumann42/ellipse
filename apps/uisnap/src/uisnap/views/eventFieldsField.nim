## Structured editor for one emits declaration's payload fields:
## one row per field (name, type text with a common-types combo,
## remove), plus Add field. Rows live in
## st.wfEmits[emitIdx].fields; structural changes bump
## widgetFormRev so the dialog rebuilds its row set.

import std/strutils
import ellipse/ui/widgets
import ../model/types
import ../model/widgetForm

widget EventFieldsField(st: var EditorUiState,
                        emitIdx: int) -> WidgetNode {.Region.}:
  watches st.widgetFormRev
  var nodes: seq[WidgetNode]
  var addHit = false
  var remFieldIdx = -1
  if emitIdx in 0 ..< st.wfEmits.len:
    for f in 0 ..< st.wfEmits[emitIdx].fields.len:
      var remHit = false
      var pickedType = -1
      let remBtn = Button(widgetId("uisnap/wf-emit-field-del/" &
          $emitIdx & "/" & $f), "X"):
        event Pressed:
          remHit = true
      let nameF = st.wfEmits[emitIdx].fields[f].name.bound(v):
        TextField(widgetId("uisnap/wf-emit-field-name/" &
          $emitIdx & "/" & $f), v, "field", width = 120)
      let typeF = st.wfEmits[emitIdx].fields[f].typ.bound(v):
        TextField(widgetId("uisnap/wf-emit-field-type/" &
          $emitIdx & "/" & $f), v, "type", width = 140)
      let typeCombo = handleEvents:
        event Picked(e):
          pickedType = e.index
        ComboBox(widgetId("uisnap/wf-emit-field-typecombo/" &
            $emitIdx & "/" & $f),
          "uisnap/wf-emit-field-typecombo/" & $emitIdx & "/" & $f,
          commonTypes, st.wfEmits[emitIdx].fields[f].typeIdx,
          placeholder = "type...", width = 120)
      let rowNode = currentUi().gui.build:
        Row(gap = 4'px):
          insert nameF
          insert typeF
          insert typeCombo
          insert remBtn
      nodes.add rowNode
      if pickedType >= 0:
        st.wfEmits[emitIdx].fields[f].typ := commonTypes[pickedType]
      if remHit:
        remFieldIdx = f
    let addBtn = Button(widgetId("uisnap/wf-emit-field-add/" &
        $emitIdx), "Add field"):
      event Pressed:
        addHit = true
    nodes.add addBtn
  if remFieldIdx >= 0:
    removeWidgetFormEmitField(st, emitIdx, remFieldIdx)
  elif addHit:
    addWidgetFormEmitField(st, emitIdx)
  currentUi().gui.build:
    Column(gap = 3'px, padding = Insets(left: 18'px)):
      for node in nodes:
        insert node
