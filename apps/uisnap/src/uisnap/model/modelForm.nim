import std/[os, sets, strutils]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[catalog, projectSource, types]

proc modelOptions*(m: EditorModel): seq[ProjectType] =
  for model in m.projectTypes:
    if model.isModel:
      result.add model

proc addModelField*(st: var EditorUiState; field = ModelField(exported: true)) =
  st.modelRows.add ModelFormFieldRow(name: watched(field.name),
    typ: watched(field.typ), exported: field.exported)
  st.modelRevision := st.modelRevision.value + 1

proc removeModelField*(st: var EditorUiState; i: int) =
  st.modelRows.delete(i)
  st.modelRevision := st.modelRevision.value + 1

proc selectModel*(m: EditorModel; st: var EditorUiState; choice: int) =
  st.modelChoice = choice
  st.modelEditing = ""
  st.modelFile = m.activeFile
  st.modelName := ""
  st.modelError := ""
  st.modelRows = @[]
  let options = modelOptions(m)
  if choice in 0 ..< options.len:
    let model = options[choice]
    st.modelEditing = model.name
    st.modelFile = model.file
    st.modelName := model.name
    for field in model.fields:
      addModelField(st, field)
  else:
    for i, file in m.files:
      if file.path.extractFilename == "state.nim" and
          file.path.parentDir == projectModuleDir(m):
        st.modelFile = i
        break
    addModelField(st)
  st.modelRevision := st.modelRevision.value + 1

proc openModels*(m: EditorModel; st: var EditorUiState) =
  let options = modelOptions(m)
  var choice = -1
  for i, option in options:
    if option.name == "AppState":
      choice = i
      break
  selectModel(m, st, choice)
  st.showModels := true

proc saveModelForm*(m: var EditorModel; st: var EditorUiState) =
  let name = st.modelName.value.strip()
  if not name.validIdentifier():
    st.modelError := "Enter a valid Nim type name."
    return
  let file = st.modelFile
  if file notin 0 ..< m.files.len:
    st.modelError := "Open a project file before defining a model."
    return
  let path = m.files[file].path
  let source = renderDoc(m.files[file].doc)
  let (root, errors) = nimToNif(source, path)
  if errors.len > 0:
    st.modelError := errors[0]
    return
  let localTypes = projectTypes(root, file)
  var existing, appState: ProjectType
  for item in localTypes:
    if item.name == st.modelEditing:
      existing = item
    if item.name == "AppState":
      appState = item
  if st.modelEditing.len > 0 and not existing.editable:
    st.modelError := "Open this declaration in Project Source to edit it."
    return
  if st.modelEditing.len == 0:
    for item in m.projectTypes:
      if normalizedIdent(name) == normalizedIdent(item.name):
        st.modelError := "A project type named " & item.name & " already exists."
        return

  let exported = existing.name.len == 0 or existing.exported
  var definition = name & (if exported: "*" else: "") &
    (if existing.reference: " = ref object\n" else: " = object\n")
  var used = initHashSet[string]()
  var expressions: seq[string]
  let indent = if existing.name.len > 0: existing.column else: 2
  var lines = source.splitLines(keepEol = true)
  let inline = existing.firstLine > 0 and
    lines[existing.firstLine - 1][0 ..< indent].strip().len > 0
  for row in st.modelRows:
    let field = row.name.value.strip()
    let typ = row.typ.value.strip()
    if field.len == 0 and typ.len == 0:
      continue
    if not field.validIdentifier() or normalizedIdent(field) in used:
      st.modelError := "Each field needs a unique Nim identifier."
      return
    if typ.len == 0 or typ.find({'\n', '\r', ';', '#'}) >= 0:
      st.modelError := "Enter a Nim type for " & field & "."
      return
    let (probe, errs) = nimToNif("type Probe = object\n  field: " & typ)
    let parsedTypes = projectTypes(probe, 0)
    if errs.len > 0 or parsedTypes.len != 1 or not parsedTypes[0].editable or
        parsedTypes[0].fields.len != 1:
      st.modelError := "Invalid type for " & field & "."
      return
    used.incl normalizedIdent(field)
    expressions.add typ
    definition.add repeat(' ', if inline: 2 else: indent + 2) & field &
      (if row.exported: "*" else: "") & ": " & typ & "\n"

  var updated: string
  if existing.name.len > 0:
    let first = existing.firstLine - 1
    updated = lines[0 ..< first].join() & lines[first][0 ..< indent] &
      definition & lines[existing.lastLine .. ^1].join()
  elif appState.firstLine > 0 and appState.column == 2 and
      lines[appState.firstLine - 1][0 ..< appState.column].strip().len == 0:
    # Keep related state objects in one type section, including forward refs.
    let first = appState.firstLine - 1
    updated = lines[0 ..< first].join() & "  " & definition &
      lines[first .. ^1].join()
  elif appState.firstLine > 0 and
      lines[appState.firstLine - 1][0 ..< appState.column].strip() == "type":
    let first = appState.firstLine - 1
    updated = lines[0 ..< first].join() & "type\n  " & definition & "\n" &
      lines[first .. ^1].join()
  else:
    updated = source
    if updated.len > 0:
      if not updated.endsWith("\n"): updated.add '\n'
      updated.add '\n'
    updated.add "type\n  " & definition
  let imports = modelImports(m, path, updated, expressions)
  let error = commitProjectSource(m, st, file, path, imports & updated)
  if error.len > 0:
    st.modelError := error
    return
  for i, option in modelOptions(m):
    if option.file == file and option.name == name:
      selectModel(m, st, i)
      break
