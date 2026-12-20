## New/edit widget dialog: a Modal with tabs for the widget head
## (name, category, return type, feature pragmas), parameters,
## events (emits declarations and handlers), and body plus the
## optional code blocks above/below the definition. Modal pattern
## mirrors ProjectDialog (closing latch until DialogClosed).

import std/[algorithm, sequtils, strutils]
import ellipse/ui/widgets
import ./enumField
import ./eventFieldsField
import ../model/types
import ../model/widgetForm

proc emitHasFields(st: EditorUiState; name: string): bool =
  ## true when the named emits declaration carries payload fields
  ## (interactive events and plain references carry none)
  for e in st.wfEmits:
    if e.name.value.strip() == name:
      for f in e.fields:
        if f.name.value.strip().len > 0 or
            f.typ.value.strip().len > 0:
          return true
      return false
  false

proc wrapFormText(s: string; widthChars: int): seq[string] =
  ## word-wrap for long error lines (Label does not wrap)
  var cur = ""
  for word in s.splitWhitespace():
    if cur.len == 0:
      cur = word
    elif cur.len + 1 + word.len <= widthChars:
      cur.add " " & word
    else:
      result.add cur
      cur = word
  if cur.len > 0:
    result.add cur

widget WidgetFormDialog(m: var EditorModel,
                        st: var EditorUiState) -> WidgetNode {.Region.}:
  emits WidgetFormCreateRequested()
  emits WidgetSaveRequested()
  watches st.showWidgetForm, st.widgetFormRev, st.widgetFormTab,
    st.wfName, st.wfCategory, st.wfReturn, st.wfFocusable, st.wfHot,
    st.wfInteractive, st.wfContainer, st.wfRegion, st.wfBody, st.wfAbove,
    st.wfBelow, st.wfError
  let openNow = st.showWidgetForm.value
  let editing = st.wfEditing
  let nameId = widgetId("uisnap/wf-name")
  if openNow and not st.wfWasOpen:
    setFocus(nameId)
  st.wfWasOpen = openNow
  if openNow:
    st.wfShown = true
  if not st.wfShown:
    return WidgetNode()
  let closing = not openNow
  let tab = st.widgetFormTab.value
  var content, footer: seq[WidgetNode]
  var cancelHit, confirmHit, addParamHit, addEmitHit, addHandlerHit: bool
  var remParamIdx = -1
  var remEmitIdx = -1
  var remHandlerIdx = -1
  var dismissReason = ""
  var gone = false
  if st.wfError.value.len > 0:
    for line in wrapFormText(st.wfError.value, 66):
      content.add Label(line, size = 13, muted = true, height = 18)
  let tabs = st.widgetFormTab.bound(v):
    TabStrip("uisnap/wf-tab", ["Widget", "Params", "Events", "Body & code"], v)
  content.add tabs
  if tab == 0:
    if editing.len > 0:
      content.add Label("Editing " & editing &
        " - renaming moves the definition to the new name's file when it has its own",
        size = 13, muted = true, height = 20)
    let nameF = st.wfName.bound(v):
      TextField(nameId, v, "MyWidget", width = 240)
    content.add Labeled("Widget name", nameF)
    var cats: seq[string]
    for c in widgetCategories():
      cats.add c
    for f in m.files:
      for t in f.doc.tops:
        if t.isWidget and t.category.len > 0 and t.category notin cats:
          cats.add t.category
    if "custom" notin cats:
      cats.add "custom"
    cats.sort()
    let catF = st.wfCategory.bound(v):
      EnumField(widgetId("uisnap/wf-category"), v, cats, cats, width = 240)
    content.add Labeled("Category", catF)
    let retF = st.wfReturn.bound(v):
      EnumField(widgetId("uisnap/wf-return"), v,
        ["WidgetNode", "bool", "(none)"], ["WidgetNode", "bool", ""],
        width = 240)
    content.add Labeled("Return type", retF)
    content.add Label("Features (pragmas)", size = 13, height = 20)
    let featF = st.wfFocusable.bound(v):
      Checkbox(widgetId("uisnap/wf-feat-focusable"), "Focusable", v)
    content.add featF
    let hotF = st.wfHot.bound(v):
      Checkbox(widgetId("uisnap/wf-feat-hot"), "Hot", v)
    content.add hotF
    let intF = st.wfInteractive.bound(v):
      Checkbox(widgetId("uisnap/wf-feat-interactive"), "Interactive", v)
    content.add intF
    let conF = st.wfContainer.bound(v):
      Checkbox(widgetId("uisnap/wf-feat-container"), "Container", v)
    content.add conF
    let regF = st.wfRegion.bound(v):
      Checkbox(widgetId("uisnap/wf-feat-region"), "Region", v)
    content.add regF
    for line in wrapFormText("Focusable injects id + tabIndex. Interactive turns its block into event handlers and needs an id. Container binds its block to the openArray parameter. Hot keeps the body out of the app binary (return void or bool). Region caches the widget in its own region.", 66):
      content.add Label(line, size = 13, muted = true, height = 18)
  elif tab == 1:
    for line in wrapFormText("One row per parameter: name, then a type or a default (widget heads cannot combine both), var for var params. A proc type in the last row is a block slot.", 66):
      content.add Label(line, size = 13, muted = true, height = 18)
    if st.wfParams.len == 0:
      content.add Label("No parameters.", size = 13, muted = true, height = 20)
    for i in 0 ..< st.wfParams.len:
      var remHit = false
      let remBtn = Button(widgetId("uisnap/wf-param-del/" & $i), "X"):
        event Pressed:
          remHit = true
      let nameF = st.wfParams[i].name.bound(v):
        TextField(widgetId("uisnap/wf-param-name/" & $i), v, "name",
          width = 100)
      let typeF = st.wfParams[i].typ.bound(v):
        TextField(widgetId("uisnap/wf-param-type/" & $i), v, "type",
          width = 130)
      var pickedType = -1
      let typeCombo = handleEvents:
        event Picked(e):
          pickedType = e.index
        ComboBox(widgetId("uisnap/wf-param-typecombo/" & $i),
          "uisnap/wf-param-typecombo/" & $i, commonTypes,
          st.wfParams[i].typeIdx, placeholder = "type...", width = 120)
      let defF = st.wfParams[i].defaultText.bound(v):
        TextField(widgetId("uisnap/wf-param-def/" & $i), v, "default",
          width = 130)
      let varF = st.wfParams[i].isVar.bound(v):
        Checkbox(widgetId("uisnap/wf-param-var/" & $i), "var", v)
      let rowNode = currentUi().gui.build:
        Row(gap = 4'px):
          insert nameF
          insert typeF
          insert typeCombo
          insert defF
          insert varF
          insert remBtn
      content.add rowNode
      if pickedType >= 0:
        st.wfParams[i].typ := commonTypes[pickedType]
      if remHit:
        remParamIdx = i
    let addParamBtn = Button(widgetId("uisnap/wf-param-add"),
        "Add parameter"):
      event Pressed:
        addParamHit = true
    content.add addParamBtn
  elif tab == 2:
    for line in wrapFormText("Emits declarations: name plus structured field rows below. No field rows = reference to an already-defined event. The combo lists well-known events.", 66):
      content.add Label(line, size = 13, muted = true, height = 18)
    if st.wfEmits.len == 0:
      content.add Label("No emits declarations.", size = 13, muted = true,
        height = 20)
    for i in 0 ..< st.wfEmits.len:
      var remHit = false
      var pickedName = -1
      let remBtn = Button(widgetId("uisnap/wf-emit-del/" & $i), "X"):
        event Pressed:
          remHit = true
      let nameF = st.wfEmits[i].name.bound(v):
        TextField(widgetId("uisnap/wf-emit-name/" & $i), v, "Saved",
          width = 150)
      let nameCombo = handleEvents:
        event Picked(e):
          pickedName = e.index
        ComboBox(widgetId("uisnap/wf-emit-namecombo/" & $i),
          "uisnap/wf-emit-namecombo/" & $i, knownEventNames,
          st.wfEmits[i].nameIdx, placeholder = "known event...",
          width = 150)
      let rowNode = currentUi().gui.build:
        Row(gap = 4'px):
          insert nameF
          insert nameCombo
          insert remBtn
      content.add rowNode
      if pickedName >= 0:
        st.wfEmits[i].name := knownEventNames[pickedName]
      if remHit:
        remEmitIdx = i
      content.add EventFieldsField(st, i)
    let addEmitBtn = Button(widgetId("uisnap/wf-emit-add"), "Add emits"):
      event Pressed:
        addEmitHit = true
    content.add addEmitBtn
    for line in wrapFormText("Event handlers: pick the event in the combo (Interactive events appear when Interactive is checked, plus your emits declarations). Binding is the payload name; fieldless events have none.", 66):
      content.add Label(line, size = 13, muted = true, height = 18)
    if st.wfHandlers.len == 0:
      content.add Label("No handlers.", size = 13, muted = true, height = 20)
    var baseHandlerOptions: seq[string]
    if st.wfInteractive.value:
      for n in interactiveEventNames:
        if n notin baseHandlerOptions:
          baseHandlerOptions.add n
    for e in st.wfEmits:
      let nm = e.name.value.strip()
      if nm.len > 0 and nm notin baseHandlerOptions:
        baseHandlerOptions.add nm
    for h in st.wfHandlers:
      let nm = h.name.value.strip()
      if nm.len > 0 and nm notin baseHandlerOptions:
        baseHandlerOptions.add nm
    for i in 0 ..< st.wfHandlers.len:
      var remHit = false
      var pickedHandler = -1
      var opts: seq[string]
      for n in baseHandlerOptions:
        var usedByOther = false
        for j, h2 in st.wfHandlers:
          if j != i and h2.name.value.strip() == n:
            usedByOther = true
        if not usedByOther:
          opts.add n
      var nameIdx = opts.find(st.wfHandlers[i].name.value.strip())
      let remBtn = Button(widgetId("uisnap/wf-handler-del/" & $i), "X"):
        event Pressed:
          remHit = true
      let nameCombo = handleEvents:
        event Picked(e):
          pickedHandler = e.index
        ComboBox(widgetId("uisnap/wf-handler-namecombo/" & $i),
          "uisnap/wf-handler-namecombo/" & $i, opts, nameIdx,
          placeholder = "event...", width = 170)
      if pickedHandler >= 0:
        let picked = opts[pickedHandler]
        st.wfHandlers[i].name := picked
        if emitHasFields(st, picked):
          if st.wfHandlers[i].binding.value.strip().len == 0:
            st.wfHandlers[i].binding := "e"
        else:
          st.wfHandlers[i].binding := ""
      let bindF = st.wfHandlers[i].binding.bound(v):
        TextField(widgetId("uisnap/wf-handler-bind/" & $i), v, "e",
          width = 110)
      let headRow = currentUi().gui.build:
        Row(gap = 4'px):
          insert nameCombo
          insert bindF
          insert remBtn
      content.add headRow
      let bodyF = st.wfHandlers[i].body.bound(v):
        MultilineField(widgetId("uisnap/wf-handler-body/" & $i), v,
          "handler nim", width = 460, rows = 3, maxLines = 8)
      content.add bodyF
      if remHit:
        remHandlerIdx = i
    let addHandlerBtn = Button(widgetId("uisnap/wf-handler-add"),
        "Add handler"):
      event Pressed:
        addHandlerHit = true
    content.add addHandlerBtn
  else:
    content.add Label("Body (Nim statements; emits and event lines come from the Events tab)",
      size = 13, muted = true, height = 20)
    let bodyF = st.wfBody.bound(v):
      MultilineField(widgetId("uisnap/wf-body"), v, "widget nim",
        width = 560, rows = 7, maxLines = 18)
    content.add bodyF
    content.add Label("Above the widget (same nim file: imports, helpers, state)",
      size = 13, muted = true, height = 20)
    let aboveF = st.wfAbove.bound(v):
      MultilineField(widgetId("uisnap/wf-above"), v, "above nim",
        width = 560, rows = 4, maxLines = 10)
    content.add aboveF
    content.add Label("Below the widget (same nim file)",
      size = 13, muted = true, height = 20)
    let belowF = st.wfBelow.bound(v):
      MultilineField(widgetId("uisnap/wf-below"), v, "below nim",
        width = 560, rows = 4, maxLines = 10)
    content.add belowF
  let cancelBtn = Button(widgetId("uisnap/wf-cancel"), "Cancel"):
    event Pressed:
      cancelHit = true
  footer.add cancelBtn
  let confirmBtn = Button(widgetId("uisnap/wf-confirm"),
    if editing.len > 0: "Save changes" else: "Create widget",
    selected = true):
    event Pressed:
      confirmHit = true
  footer.add confirmBtn
  let enterHit = tab == 0 and input.hasKey(Enter) and focused(nameId)
  ensureWidgetFormConstraints(st)
  ## equal tab heights: a spacer at the end of the content pads
  ## shorter tabs to the tallest natural panel height seen. The
  ## panel height lags one frame and the spacer is always present
  ## (at least 1px) so the constant gaps cancel out of the
  ## measurement; a tab switch or a changed measurement
  ## invalidates all regions until the spacer converges (a plain
  ## requestFrame would replay the cached dialog segment).
  let panelBounds = currentUi().gui.layerPanel(
    widgetId("uisnap/widget-form-dialog"))
  var spacerH = st.wfSpacerH
  if panelBounds.isSome:
    let naturalH = panelBounds.get.h - st.wfSpacerH
    if naturalH > st.wfTabMaxH:
      st.wfTabMaxH = naturalH
    spacerH = max(1'f32, st.wfTabMaxH - naturalH)
    if abs(naturalH - st.wfBoxSeenH) > 0.5'f32 or
        spacerH != st.wfSpacerH:
      st.wfBoxSeenH = naturalH
      invalidateAll()
  else:
    invalidateAll()
  if tab != st.wfLastTab:
    st.wfLastTab = tab
    invalidateAll()
  st.wfSpacerH = spacerH
  content.add Label("", height = spacerH)
  handleEvents:
    event DialogDismissed(e):
      dismissReason = e.reason
    event DialogClosed:
      gone = true
    discard Modal("uisnap/widget-form-dialog",
      if editing.len > 0: "Edit widget" else: "New widget",
      content, footer, width = 680'f32,
      header = DialogHeader(enabled: true, draggable: true,
        closeButton: true, fullscreen: true),
      closing = closing)
  if gone:
    st.wfShown = false
  elif closing:
    discard
  else:
    if remParamIdx >= 0:
      removeWidgetFormParam(st, remParamIdx)
    elif remEmitIdx >= 0:
      removeWidgetFormEmit(st, remEmitIdx)
    elif remHandlerIdx >= 0:
      removeWidgetFormHandler(st, remHandlerIdx)
    elif addParamHit:
      addWidgetFormParam(st)
    elif addEmitHit:
      addWidgetFormEmit(st)
    elif addHandlerHit:
      addWidgetFormHandler(st)
    elif confirmHit or enterHit:
      if editing.len > 0:
        emit WidgetSaveRequested()
      else:
        emit WidgetFormCreateRequested()
    elif cancelHit or dismissReason.len > 0:
      st.showWidgetForm := false
  WidgetNode()
