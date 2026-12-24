import ellipse/ui/widgets
import ../model/[lookup, modelForm, projectSource, types, widgetForm]
import ./[modelTypeField, nimCodeField]

const WorkspaceHeader = DialogHeader(enabled: true, draggable: true,
  closeButton: true, fullscreen: true)

widget ProjectModelsDialog(m: var EditorModel,
                           st: var EditorUiState) -> WidgetNode {.Region.}:
  watches m.version, st.showModels, st.modelRevision, st.modelName, st.modelError
  let shown = st.showModels.value
  if shown:
    st.modelsShown = true
  if not st.modelsShown:
    return WidgetNode()
  let options = modelOptions(m)
  var labels = @["New model"]
  for option in options:
    labels.add option.name & "  ·  " & projectFileLabel(m, option.file)
  var picked = st.modelChoice + 1
  var changed = false
  let chooser = handleEvents:
    event Picked:
      changed = true
    ComboBox(widgetId("uisnap/model-select"), "uisnap/model-select",
      labels, picked, width = 475)
  var body = @[chooser]
  var footer: seq[WidgetNode]
  var add, save, close, gone: bool
  var remove = -1
  if st.modelError.value.len > 0:
    body.add Label(st.modelError.value, muted = true, height = 22)
  let choice = st.modelChoice
  if choice notin 0 ..< options.len or options[choice].editable:
    if choice < 0:
      let name = st.modelName.bound(v):
        TextField(widgetId("uisnap/model-name"), v, "Model name", width = 250)
      body.add name
    let choices = typeChoices(m.projectTypes, CommonTypes)
    var fields: seq[WidgetNode]
    for i in 0 ..< st.modelRows.len:
      let key = "uisnap/model-field/" & $i
      let name = st.modelRows[i].name.bound(v):
        TextField(widgetId(key), v, "Field name", width = 150)
      let typ = st.modelRows[i].typ.bound(v):
        ModelTypeField("uisnap/model-type/" & $i, v, choices)
      var deleted = false
      let del = Button(widgetId("uisnap/model-remove/" & $i), "Remove"):
        event Pressed:
          deleted = true
      fields.add row([name, typ, del], gap = 6'px)
      if deleted:
        remove = i
    let fieldHeight = fields.len.float32 * 34 - 6
    let available = max(98'f32, min(360'f32, viewport().h - 210))
    if fieldHeight > available:
      body.add Column(fields, id = widgetId("uisnap/model-fields"), gap = 6'px,
        height = px(available), overflowY = OverflowMode.Auto)
    else:
      body.add fields
    let addBtn = Button(widgetId("uisnap/model-add-field"), "Add field"):
      event Pressed:
        add = true
    let saveBtn = Button(widgetId("uisnap/model-save"),
        if choice < 0: "Create model" else: "Save model", selected = true):
      event Pressed:
        save = true
    footer.add [addBtn, saveBtn]
  else:
    body.add Label("Edit this declaration in Project Source.", height = 24)
  let closeBtn = Button(widgetId("uisnap/model-close"), "Close"):
    event Pressed:
      close = true
  footer.add closeBtn
  handleEvents:
    event DialogDismissed:
      close = true
    event DialogClosed:
      gone = true
    discard Modal("uisnap/models-dialog", "Project models", body, footer,
      width = 620, header = WorkspaceHeader, closing = not shown)
  if gone:
    st.modelsShown = false
  elif shown:
    if changed:
      selectModel(m, st, picked - 1)
    elif remove >= 0:
      removeModelField(st, remove)
    elif add:
      addModelField(st)
    elif save:
      saveModelForm(m, st)
    elif close:
      st.showModels := false
  WidgetNode()

widget ProjectSourceDialog(m: var EditorModel,
                           st: var EditorUiState) -> WidgetNode {.Region.}:
  watches m.version, st.showProjectSource, st.sourceText, st.sourceName, st.sourceError
  let shown = st.showProjectSource.value
  if shown:
    st.projectSourceShown = true
  if not st.projectSourceShown:
    return WidgetNode()
  let dirty = st.sourceText.value != st.sourceBaseline or st.sourceName.value.len > 0
  var labels = @["New Nim module"]
  for i in 0 ..< m.files.len:
    labels.add projectFileLabel(m, i)
  var picked = st.sourceFile + 1
  var changed = false
  let chooser = handleEvents:
    event Picked:
      changed = true
    ComboBox(widgetId("uisnap/source-select"), "uisnap/source-select",
      labels, picked, width = 465)
  var body = @[chooser]
  if st.sourceFile < 0:
    let name = st.sourceName.bound(v):
      TextField(widgetId("uisnap/source-name"), v, "Module name", width = 280)
    body.add name
  var bindings: seq[CompletionBinding]
  if st.sourceFile >= 0:
    for name in m.projectWidgets:
      if m.defFileOf.getOrDefault(name, -1) == st.sourceFile:
        for p in projectWidgetParams(m, name):
          if (p.name, p.typeText) notin bindings:
            bindings.add (p.name, p.typeText)
  let editorRows = clamp(int((viewport().h - 250) / 22), 4, 15)
  let editorWidth = min(680'f32, max(280'f32, viewport().w - 96))
  let code = st.sourceText.bound(v):
    NimCodeField(widgetId("uisnap/source-code/" & $st.sourceFile),
      v, m.projectTypes, bindings, width = editorWidth, rows = editorRows)
  body.add code
  body.add Label("F2 for model and field completion", muted = true, height = 18)
  if st.sourceError.value.len > 0:
    body.add Label(st.sourceError.value, muted = true, height = 21)
  var save, reset, close, gone: bool
  let saveBtn = Button(widgetId("uisnap/source-save"), "Save source", selected = true):
    event Pressed:
      save = true
  let resetBtn = Button(widgetId("uisnap/source-reset"), "Discard edits"):
    event Pressed:
      reset = true
  let closeBtn = Button(widgetId("uisnap/source-close"), "Close"):
    event Pressed:
      close = true
  let footer = if dirty: @[saveBtn, resetBtn, closeBtn] else: @[saveBtn, closeBtn]
  handleEvents:
    event DialogDismissed:
      close = true
    event DialogClosed:
      gone = true
    discard Modal("uisnap/source-dialog", "Project source", body, footer,
      width = 750, header = WorkspaceHeader, closing = not shown)
  if gone:
    st.projectSourceShown = false
  elif shown:
    if save:
      saveProjectSource(m, st)
    elif reset:
      selectSourceFile(m, st, st.sourceFile)
      invalidateAll()
    elif changed or close:
      if dirty:
        st.sourceError := "Save or discard your edits before leaving this file."
      elif changed:
        selectSourceFile(m, st, picked - 1)
        invalidateAll()
      else:
        st.showProjectSource := false
  WidgetNode()
