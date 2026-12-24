## Widget form model ops: collect and validate the new-widget dialog
## fields, render a complete widget definition (head, pragmas,
## emits/handler lines, body) plus the optional code blocks above
## and below it, and write it to its own nim file in the project.
## The customWidgets consolidation module is regenerated whenever
## the set of dedicated widget files changes.
##
## Validation mirrors the widget macro rules (mwidget) that can be
## checked without a compile: feature combinations, Container and
## Interactive requirements, Hot return limits. Syntax is checked
## by parsing the assembled file before anything is written.

import std/[algorithm, os, sets, strutils, tables]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, catalog, editor, selection]
import ./project

type
  WidgetFormParam* = object
    name*, typ*, defaultText*: string
    isVar*: bool

  WidgetFormEmit* = object
    name*, fields*: string

  WidgetFormHandler* = object
    name*, binding*, body*: string

  WidgetFormData* = object
    name*, category*, returnType*: string
    features*: seq[string]
    params*: seq[WidgetFormParam]
    emits*: seq[WidgetFormEmit]
    handlers*: seq[WidgetFormHandler]
    body*, above*, below*: string

proc widgetFileStem*(name: string): string =
  if name.len == 0:
    return
  name[0].toLowerAscii() & name[1 .. ^1]

proc bumpFormRev(st: var EditorUiState) =
  st.widgetFormRev := st.widgetFormRev.value + 1

proc paramRow(name = "", typ = "", defaultText = "", isVar = false):
    WidgetFormParamRow =
  WidgetFormParamRow(name: watched(name), typ: watched(typ),
    defaultText: watched(defaultText), isVar: watched(isVar))

const InteractiveEventNames* = ["Pressed", "Released", "HoverEntered",
  "HoverLeft", "FocusGained", "FocusLost"]

const KnownEventNames* = ["Pressed", "Released", "HoverEntered",
  "HoverLeft", "FocusGained", "FocusLost", "Toggled", "Picked",
  "TextChanged", "TextCommitted", "NumberChanged", "MenuPicked",
  "SliderChanged", "DialogDismissed", "DialogClosed"]

const CommonTypes* = ["string", "int", "float", "float32", "bool",
  "WidgetId", "WidgetNode", "Color", "Length", "seq[string]",
  "openArray[WidgetNode]", "proc(): void"]

proc fieldRow(name = "", typ = ""): WidgetFormFieldRow =
  WidgetFormFieldRow(name: watched(name), typ: watched(typ))

proc addWidgetFormParam*(st: var EditorUiState) =
  st.wfParams.add paramRow()
  bumpFormRev(st)

proc removeWidgetFormParam*(st: var EditorUiState; i: int) =
  if i in 0 ..< st.wfParams.len:
    st.wfParams.delete(i)
    bumpFormRev(st)

proc addWidgetFormEmit*(st: var EditorUiState) =
  st.wfEmits.add WidgetFormEmitRow(name: watched(""), nameIdx: -1)
  bumpFormRev(st)

proc addWidgetFormEmitField*(st: var EditorUiState; emitIdx: int) =
  if emitIdx in 0 ..< st.wfEmits.len:
    st.wfEmits[emitIdx].fields.add fieldRow()
    bumpFormRev(st)

proc removeWidgetFormEmitField*(st: var EditorUiState; emitIdx,
                               fieldIdx: int) =
  if emitIdx in 0 ..< st.wfEmits.len and
      fieldIdx in 0 ..< st.wfEmits[emitIdx].fields.len:
    st.wfEmits[emitIdx].fields.delete(fieldIdx)
    bumpFormRev(st)

proc removeWidgetFormEmit*(st: var EditorUiState; i: int) =
  if i in 0 ..< st.wfEmits.len:
    st.wfEmits.delete(i)
    bumpFormRev(st)

proc addWidgetFormHandler*(st: var EditorUiState) =
  st.wfHandlers.add WidgetFormHandlerRow(name: watched(""),
    binding: watched(""), body: watched(""))
  bumpFormRev(st)

proc removeWidgetFormHandler*(st: var EditorUiState; i: int) =
  if i in 0 ..< st.wfHandlers.len:
    st.wfHandlers.delete(i)
    bumpFormRev(st)

proc collectWidgetForm*(st: EditorUiState): WidgetFormData =
  result.name = st.wfName.value.strip()
  result.category = st.wfCategory.value.strip()
  result.returnType = st.wfReturn.value.strip()
  if st.wfFocusable.value: result.features.add "Focusable"
  if st.wfHot.value: result.features.add "Hot"
  if st.wfInteractive.value: result.features.add "Interactive"
  if st.wfContainer.value: result.features.add "Container"
  if st.wfRegion.value: result.features.add "Region"
  for row in st.wfParams:
    let p = WidgetFormParam(name: row.name.value.strip(),
      typ: row.typ.value.strip(), defaultText: row.defaultText.value.strip(),
      isVar: row.isVar.value)
    if p.name.len == 0 and p.typ.len == 0 and p.defaultText.len == 0 and
        not p.isVar:
      continue ## untouched empty row
    result.params.add p
  for row in st.wfEmits:
    var fieldParts: seq[string]
    for f in row.fields:
      let fname = f.name.value.strip()
      let ftyp = f.typ.value.strip()
      if fname.len == 0 and ftyp.len == 0:
        continue
      fieldParts.add(if ftyp.len > 0: fname & ": " & ftyp else: fname)
    let e = WidgetFormEmit(name: row.name.value.strip(),
      fields: fieldParts.join(", "))
    if e.name.len == 0 and e.fields.len == 0:
      continue
    result.emits.add e
  for row in st.wfHandlers:
    let h = WidgetFormHandler(name: row.name.value.strip(),
      binding: row.binding.value.strip(), body: row.body.value.strip())
    if h.name.len == 0 and h.binding.len == 0 and h.body.len == 0:
      continue
    result.handlers.add h
  result.body = st.wfBody.value
  result.above = st.wfAbove.value
  result.below = st.wfBelow.value

proc isIdentText(s: string): bool =
  if s.len == 0:
    return false
  if s[0] notin 'a' .. 'z' and s[0] notin 'A' .. 'Z' and s[0] != '_':
    return false
  for c in s:
    if c notin 'a' .. 'z' and c notin 'A' .. 'Z' and c notin '0' .. '9' and
        c != '_':
      return false
  true

proc splitTopLevel(s: string): seq[string] =
  ## split on commas outside (), [] and {}
  var depth = 0
  var cur = ""
  for c in s:
    case c
    of '(', '[', '{':
      inc depth
      cur.add c
    of ')', ']', '}':
      dec depth
      cur.add c
    of ',':
      if depth == 0:
        result.add cur.strip()
        cur = ""
      else:
        cur.add c
    else:
      cur.add c
  if cur.strip().len > 0:
    result.add cur.strip()

proc hasSlotParam(d: WidgetFormData): bool =
  d.params.len > 0 and d.params[^1].typ.strip().startsWith("proc")

proc validateWidgetForm*(m: EditorModel; d: WidgetFormData;
                         editing: string): string =
  ## "" when valid; otherwise a problem the dialog shows verbatim.
  ## editing is the widget name being edited ("" when creating).
  if d.name.len == 0:
    return "widget name is empty"
  if not isIdentText(d.name):
    return "widget name must be a Nim identifier: " & d.name
  if d.name[0] notin 'A' .. 'Z':
    return "widget name should start with a capital letter: " & d.name
  if d.name != editing and d.name in m.projectWidgets:
    return "a widget named " & d.name &
      " already exists in this project"
  if '"' in d.category or '\n' in d.category:
    return "category must not contain quotes or newlines"
  if '\n' in d.returnType:
    return "return type must be one line"
  var seenParams: HashSet[string]
  for p in d.params:
    if p.name.len == 0:
      return "a parameter row has no name"
    if not isIdentText(p.name):
      return "parameter name must be a Nim identifier: " & p.name
    if p.name in seenParams:
      return "duplicate parameter: " & p.name
    seenParams.incl p.name
    if p.typ.len == 0 and p.defaultText.len == 0 and not p.isVar:
      return "parameter " & p.name & " needs a type or a default"
    if p.isVar and p.typ.len == 0:
      return "parameter " & p.name & ": var needs a type"
    if p.typ.len > 0 and p.defaultText.len > 0:
      return "parameter " & p.name &
        ": give a type or a default, not both (widget heads cannot write name: Type = default; a default alone infers the type)"
  let feat = proc(f: string): bool = f in d.features
  if feat("Container"):
    var openArrays = 0
    for p in d.params:
      let t = p.typ.strip().toLowerAscii()
      if t.startsWith("openarray["):
        inc openArrays
    if openArrays == 0:
      return "Container needs an openArray[...] parameter for its block"
    if hasSlotParam(d):
      return "Container cannot combine with a proc block slot"
    if feat("Interactive"):
      return "Container cannot combine with Interactive (its block holds handlers)"
    if feat("Hot"):
      return "Container cannot combine with Hot"
  if feat("Interactive"):
    if feat("Hot"):
      return "Interactive cannot combine with Hot"
    if hasSlotParam(d):
      return "Interactive cannot combine with a proc block slot"
    var hasId = feat("Focusable")
    for p in d.params:
      if p.name == "id" and
          ("WidgetId" in p.typ or "WidgetId" in p.defaultText):
        hasId = true
    if not hasId:
      return "Interactive needs an id: WidgetId parameter (add one, or check Focusable)"
  if feat("Hot"):
    if d.returnType.len > 0 and d.returnType != "bool":
      return "Hot widgets return nothing, or bool"
    for p in d.params:
      if "WidgetUi" in p.typ:
        return "Hot widgets resolve ui ambiently; remove the ui parameter"
  if feat("Focusable") or feat("Interactive"):
    for p in d.params:
      if p.name == "id" and "WidgetId" notin p.typ and
          "WidgetId" notin p.defaultText:
        return "the id parameter must be a WidgetId"
  var seenEmits: HashSet[string]
  for e in d.emits:
    if e.name.len == 0:
      return "an emits row has no event name"
    if not isIdentText(e.name):
      return "emits name must be a Nim identifier: " & e.name
    if e.name in seenEmits:
      return "duplicate emits declaration: " & e.name
    seenEmits.incl e.name
    if e.fields.len > 0:
      var seenFields: HashSet[string]
      for field in splitTopLevel(e.fields):
        if ':' notin field:
          return "emits " & e.name & " field needs a type: " & field &
            " (give the field a type, or remove the field row to reference a defined event)"
        let fname = field[0 ..< field.find(':')].strip()
        if not isIdentText(fname):
          return "emits " & e.name &
            " field name must be an identifier: " & fname
        if fname in seenFields:
          return "emits " & e.name & " duplicate field: " & fname
        seenFields.incl fname
  var seenHandlers: HashSet[string]
  for h in d.handlers:
    if h.name.len == 0:
      return "a handler row has no event name"
    if not isIdentText(h.name):
      return "handler name must be a Nim identifier: " & h.name
    if h.name in seenHandlers:
      return "duplicate handler: " & h.name
    seenHandlers.incl h.name
    if h.binding.len > 0 and not isIdentText(h.binding):
      return "handler " & h.name & " binding must be one identifier"
    if h.body.strip().len == 0:
      return "handler " & h.name & " has no body"
  if d.returnType == "WidgetNode" and d.body.strip().len == 0:
    return "body is empty: a WidgetNode widget must end with its root layout expression"
  ""

proc indentedLines(text, pad: string): seq[string] =
  let t = text.strip()
  if t.len == 0:
    return
  for line in t.splitLines():
    if line.strip().len == 0:
      result.add ""
    else:
      result.add pad & line

proc renderWidgetDefinition*(d: WidgetFormData): string =
  var head = "widget " & d.name
  if d.params.len > 0:
    var ps: seq[string]
    for p in d.params:
      var s = p.name
      var typ = p.typ
      if p.isVar and not typ.toLowerAscii().startsWith("var "):
        typ = "var " & typ
      if typ.len > 0:
        s.add ": " & typ
      if p.defaultText.len > 0:
        s.add " = " & p.defaultText
      ps.add s
    head.add "(" & ps.join(", ") & ")"
  if d.returnType.len > 0:
    head.add " -> " & d.returnType
  var prag: seq[string]
  if d.category.len > 0:
    prag.add "category = \"" & d.category & "\""
  for f in d.features:
    prag.add f
  if prag.len > 0:
    head.add " {." & prag.join(", ") & ".}"
  head.add ":\n"
  result = head
  var lines: seq[string]
  for e in d.emits:
    var s = "  emits " & e.name
    if e.fields.len > 0:
      s.add "(" & e.fields & ")"
    lines.add s
  for h in d.handlers:
    var s = "  event " & h.name
    if h.binding.len > 0:
      s.add "(" & h.binding & ")"
    s.add ":"
    lines.add s
    lines.add indentedLines(h.body, "    ")
  lines.add indentedLines(d.body, "  ")
  if lines.len == 0:
    result.add "  discard\n"
  else:
    result.add lines.join("\n") & "\n"

proc assembleWidgetFile*(d: WidgetFormData): string =
  ## above block, widget definition, below block; each block only
  ## when non-empty. The result is parsed as one nim file.
  let above = d.above.strip()
  if above.len > 0:
    result.add above & "\n\n"
  result.add renderWidgetDefinition(d)
  let below = d.below.strip()
  if below.len > 0:
    result.add "\n" & below & "\n"

proc resetWidgetForm*(st: var EditorUiState) =
  st.wfName := ""
  st.wfCategory := "custom"
  st.wfReturn := "WidgetNode"
  st.wfFocusable := false
  st.wfHot := false
  st.wfInteractive := false
  st.wfContainer := false
  st.wfRegion := true
  st.wfParams = @[paramRow("label", "string")]
  st.wfEmits = @[]
  st.wfHandlers = @[]
  st.wfBody := "Column(gap = 8'px, padding = 8'px):\n  Label(label)"
  st.wfAbove := "import ellipse/ui/widgets"
  st.wfBelow := ""
  st.wfError := ""
  st.wfTabMaxH = 0
  st.wfBoxSeenH = -1
  st.wfSpacerH = 1
  st.wfLastTab = -1
  st.widgetFormTab := 0

proc openNewWidgetForm*(m: var EditorModel; st: var EditorUiState) =
  resetWidgetForm(st)
  st.wfEditing = ""
  st.showWidgetForm := true
  bumpFormRev(st)
  bump(m)

proc openEditWidgetForm*(m: var EditorModel;
                         st: var EditorUiState): bool =
  var name = ""
  let idx = m.selectedTop.value
  if idx >= 0 and idx < m.doc.tops.len and m.doc.tops[idx].isWidget:
    name = m.doc.tops[idx].widgetName
  if name.len == 0 and st.defName in m.projectWidgets:
    name = st.defName
  if name.len == 0:
    m.status = "select a project widget first, then choose Edit Widget"
    bump(m)
    return false
  let fileIdx = m.defFileOf.getOrDefault(name, -1)
  if fileIdx < 0 or fileIdx >= m.files.len:
    m.status = "widget " & name & " is not defined in this project"
    bump(m)
    return false
  let d = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
  var topIdx = -1
  for i, t in d.tops:
    if t.isWidget and t.widgetName == name:
      topIdx = i
      break
  if topIdx < 0:
    m.status = "definition of " & name & " not found"
    bump(m)
    return false
  let w = widgetFormView(d, topIdx, m.knownWidgets)
  resetWidgetForm(st)
  st.wfName := w.name
  st.wfCategory := w.category
  st.wfReturn := w.returnType
  st.wfFocusable := "Focusable" in w.features
  st.wfHot := "Hot" in w.features
  st.wfInteractive := "Interactive" in w.features
  st.wfContainer := "Container" in w.features
  st.wfRegion := "Region" in w.features
  st.wfParams = @[]
  for p in w.params:
    var typ = p.typeText
    var isVar = false
    if typ.toLowerAscii().startsWith("var "):
      isVar = true
      typ = typ[4 .. ^1].strip()
    st.wfParams.add paramRow(p.name, typ,
      if p.hasDefault: p.defaultText else: "", isVar)
  st.wfEmits = @[]
  for e in w.emits:
    var emitRow = WidgetFormEmitRow(name: watched(e.name), nameIdx: -1)
    if e.fieldsText.len > 0:
      for part in splitTopLevel(e.fieldsText):
        let ci = part.find(':')
        if ci >= 0:
          emitRow.fields.add fieldRow(part[0 ..< ci].strip(),
            part[ci + 1 .. ^1].strip())
        else:
          emitRow.fields.add fieldRow(part.strip(), "")
    st.wfEmits.add emitRow
  st.wfHandlers = @[]
  for h in w.handlers:
    st.wfHandlers.add WidgetFormHandlerRow(name: watched(h.name),
      binding: watched(h.binding), body: watched(h.bodyText))
  st.wfBody := w.bodyText
  st.wfAbove := w.aboveText.strip()
  st.wfBelow := w.belowText.strip()
  st.wfEditing = name
  st.wfError := ""
  st.widgetFormTab := 0
  st.showWidgetForm := true
  bumpFormRev(st)
  true

proc ensureWidgetFormConstraints*(st: var EditorUiState) =
  ## make the form state itself valid wherever a checkbox implies
  ## another field, so checking a pragma can never strand the user
  ## at a validation error: Interactive implies Focusable (its id),
  ## Container implies an openArray parameter and excludes
  ## Interactive/Hot, Hot implies a void/bool return type.
  if st.wfContainer.value:
    if st.wfInteractive.value:
      st.wfInteractive := false
    if st.wfHot.value:
      st.wfHot := false
    var hasOpen = false
    for p in st.wfParams:
      if p.typ.value.strip().toLowerAscii().startsWith("openarray["):
        hasOpen = true
    if not hasOpen:
      st.wfParams.add paramRow("children", "openArray[WidgetNode]")
      bumpFormRev(st)
  if st.wfInteractive.value and not st.wfFocusable.value:
    st.wfFocusable := true
  if st.wfHot.value and st.wfReturn.value notin ["", "bool"]:
    st.wfReturn := ""

proc syncActiveFile(m: var EditorModel) =
  if m.files.len > 0 and m.activeFile >= 0 and
      m.activeFile < m.files.len:
    m.files[m.activeFile].doc = m.doc

proc widgetModuleDir(m: EditorModel): string =
  ## folder that widget files land in: the folder of the file that
  ## defines RootView, else the active file folder, else src/<mod>
  let rootIdx = m.defFileOf.getOrDefault("RootView", -1)
  if rootIdx >= 0 and rootIdx < m.files.len:
    return m.files[rootIdx].path.parentDir
  if m.activeFile >= 0 and m.activeFile < m.files.len:
    return m.files[m.activeFile].path.parentDir
  if m.projectName.len > 0:
    return "src" / moduleNameFor(m.projectName)
  ""

proc joinPathOrName(dir, name: string): string =
  if dir.len == 0 or dir == ".":
    name
  else:
    dir / name

proc dedicatedWidgets*(m: EditorModel):
    seq[tuple[stem, name, path: string]] =
  ## widgets defined alone in a file named after them (the form
  ## writes these; views.nim widgets stay in views.nim)
  for f in m.files:
    if f.path.extractFilename == "customWidgets.nim":
      continue
    let names = definedWidgetNames(f.doc)
    if names.len != 1:
      continue
    if f.path.extractFilename == widgetFileStem(names[0]) & ".nim":
      result.add (stem: widgetFileStem(names[0]), name: names[0],
        path: f.path)

proc refreshCustomWidgetsModule*(m: var EditorModel): string =
  ## regenerate the consolidation module from the dedicated widget
  ## files; returns its path ("" when no folder can be determined)
  let dir = widgetModuleDir(m)
  var stems: seq[string]
  for d in m.dedicatedWidgets:
    stems.add d.stem
  stems.sort()
  let path = joinPathOrName(dir, "customWidgets.nim")
  let (doc0, errors) = parseDoc(customWidgetsSource(stems), path)
  if errors.len > 0:
    return ""
  var doc = doc0
  classifyDoc(doc)
  var idx = -1
  for i, f in m.files:
    if f.path == path:
      idx = i
      break
  if idx >= 0:
    m.files[idx].doc = doc
    if idx == m.activeFile:
      m.doc = doc
  else:
    m.files.add ProjectFile(path: path, doc: doc)
  if m.projectRoot.len > 0:
    try:
      saveDoc(doc, path)
    except CatchableError as err:
      m.status = "customWidgets update failed: " & err.msg
  path

proc ensureViewsImport*(m: var EditorModel) =
  ## make the RootView file import the consolidation module, once
  var idx = m.defFileOf.getOrDefault("RootView", -1)
  if idx < 0:
    idx = m.activeFile
  if idx < 0 or idx >= m.files.len:
    return
  var doc = if idx == m.activeFile: m.doc else: m.files[idx].doc
  if "customWidgets" in renderDoc(doc):
    return
  let (root, errors) = nimToNif("import ./customWidgets\n", "snippet.nim")
  if errors.len > 0 or root.children.len == 0:
    return
  var insertAt = 0
  for i, t in doc.tops:
    let text = doc.topsText(i, i + 1).strip()
    if text.startsWith("import ") or text.startsWith("from ") or
        text.startsWith("export "):
      insertAt = i + 1
    else:
      break
  doc.tops.insert(TopNode(nif: root.children[0],
    srcText: "import ./customWidgets\n"), insertAt)
  if idx == m.activeFile:
    m.doc = doc
  m.files[idx].doc = doc
  if m.projectRoot.len > 0:
    try:
      saveDoc(doc, m.files[idx].path)
    except CatchableError as err:
      m.status = "customWidgets import failed: " & err.msg

proc rejectWidgetForm(m: var EditorModel; st: var EditorUiState;
                      problem: string): bool =
  st.wfError := problem
  m.status = "widget rejected: " & problem
  bump(m)
  false

proc parseWidgetFile(m: var EditorModel; st: var EditorUiState;
                     d: WidgetFormData; filename: string): tuple[ok: bool, doc: Doc] =
  let source = assembleWidgetFile(d)
  var expressions: seq[string]
  for param in d.params:
    expressions.add param.typ
  for event in d.emits:
    expressions.add event.fields
  expressions.add d.returnType
  let imports = modelImports(m, filename, source, expressions)
  let (doc0, errors) = parseDoc(imports & source, filename)
  if errors.len > 0:
    return (false, Doc())
  var doc = doc0
  classifyDoc(doc)
  if d.name notin definedWidgetNames(doc):
    return (false, Doc())
  (true, doc)

proc createWidgetFromForm*(m: var EditorModel;
                           st: var EditorUiState): bool =
  let d = collectWidgetForm(st)
  let problem = validateWidgetForm(m, d, "")
  if problem.len > 0:
    return rejectWidgetForm(m, st, problem)
  syncActiveFile(m)
  let dir = widgetModuleDir(m)
  let path = joinPathOrName(dir, widgetFileStem(d.name) & ".nim")
  let (ok, doc) = parseWidgetFile(m, st, d, path)
  if not ok:
    return rejectWidgetForm(m, st,
      "the assembled file does not parse; check body, above and below code")
  for f in m.files:
    if f.path == path:
      return rejectWidgetForm(m, st, "file already exists: " & path)
  if m.projectRoot.len > 0:
    try:
      saveDoc(doc, path)
    except CatchableError as err:
      return rejectWidgetForm(m, st, "write failed: " & err.msg)
  m.files.add ProjectFile(path: path, doc: doc)
  rebuildDefs(m)
  refreshKnown(m)
  discard refreshCustomWidgetsModule(m)
  ensureViewsImport(m)
  m.previewDirty = true
  if m.isScratch:
    m.dirty = true
  st.wfEditing = d.name
  ## stay on the current file/selection: creating a widget only
  ## writes its definition, it does not become the active widget
  scanIds(m)
  m.status = "created widget " & d.name & " in " & path &
    " (insert it from the finder when ready)"
  bump(m)
  true

proc saveWidgetForm*(m: var EditorModel; st: var EditorUiState): bool =
  let editing = st.wfEditing
  if editing.len == 0:
    return createWidgetFromForm(m, st)
  let d = collectWidgetForm(st)
  let problem = validateWidgetForm(m, d, editing)
  if problem.len > 0:
    return rejectWidgetForm(m, st, problem)
  let fileIdx = m.defFileOf.getOrDefault(editing, -1)
  if fileIdx < 0 or fileIdx >= m.files.len:
    return rejectWidgetForm(m, st,
      "definition of " & editing & " not found in this project")
  let (ok, doc) = parseWidgetFile(m, st, d, m.files[fileIdx].path)
  if not ok:
    return rejectWidgetForm(m, st,
      "the assembled file does not parse; check body, above and below code")
  syncActiveFile(m)
  let oldPath = m.files[fileIdx].path
  let dedicated = oldPath.extractFilename ==
      widgetFileStem(editing) & ".nim" and
    definedWidgetNames(m.files[fileIdx].doc).len == 1
  var newPath = oldPath
  if dedicated and d.name != editing:
    newPath = joinPathOrName(oldPath.parentDir,
      widgetFileStem(d.name) & ".nim")
  if m.projectRoot.len > 0:
    try:
      saveDoc(doc, newPath)
      if newPath != oldPath:
        removeFile(oldPath)
    except CatchableError as err:
      return rejectWidgetForm(m, st, "write failed: " & err.msg)
  else:
    m.dirty = m.isScratch
  m.files[fileIdx].doc = doc
  m.files[fileIdx].path = newPath
  if fileIdx == m.activeFile:
    m.doc = doc
    m.path := newPath
    for i, top in doc.tops:
      if top.isWidget and top.widgetName == d.name:
        selectTop(m, st, i)
        break
  m.previewDirty = true
  m.mapDirty = true
  rebuildDefs(m)
  refreshKnown(m)
  discard refreshCustomWidgetsModule(m)
  st.wfEditing = d.name
  scanIds(m)
  m.status = "saved widget " & d.name
  bump(m)
  true
