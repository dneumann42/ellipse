## document edits: insert/delete/move calls, apply prop/event/source
## edits. Every edit validates as Nim first; invalid input leaves the
## doc untouched. Scratch edits stay in memory until an explicit save.

import std/strutils
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup, inspector, catalog, selection, properties, project, widgetDef, previewHarness]

proc commitDoc*(m: var EditorModel): bool =
  ## sync the working doc into the project file table. In project
  ## mode edits autosave and trigger hotload. Scratch edits only
  ## invalidate the disposable preview.
  if m.files.len > 0 and m.activeFile >= 0 and m.activeFile < m.files.len:
    m.files[m.activeFile].doc = m.doc
  m.dirty = true
  m.mapDirty = true
  ## every commit mirrors into the preview copy when one is live
  ## (syncPreview no-ops without a preview root)
  m.previewDirty = true
  if m.projectRoot.len > 0:
    try:
      saveDoc(m.doc, m.path.value)
      m.dirty = false
    except CatchableError as err:
      m.status = "autosave failed: " & err.msg
  true

proc commitDefCandidate*(m: var EditorModel; defName: string;
                         candidate: NifNode): string =
  ## write a validated widget-definition candidate into its file's
  ## doc (active file commits through commitDoc; other files save
  ## directly in project mode). Shared by raw-text definition edits
  ## and structural code-form edits.
  let fileIdx = m.defFileOf.getOrDefault(defName, -1)
  if fileIdx < 0:
    return "definition of " & defName & " is read-only"
  var doc = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
  for top in doc.tops.mitems:
    if top.isWidget and top.widgetName == defName:
      top.nif = candidate
      top.dirty = true
      classifyDoc(doc)
      if fileIdx == m.activeFile:
        m.doc = doc
        discard commitDoc(m)
      else:
        if m.projectRoot.len > 0:
          try:
            saveDoc(doc, m.files[fileIdx].path)
          except CatchableError as err:
            return "autosave failed: " & err.msg
        else:
          m.dirty = true
          m.previewDirty = m.isScratch
        m.files[fileIdx].doc = doc
      return ""
  "definition not found: " & defName

proc defTopNif*(m: EditorModel; defName: string): tuple[found: bool, top: NifNode] =
  let fileIdx = m.defFileOf.getOrDefault(defName, -1)
  if fileIdx < 0: return
  let doc = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
  for t in doc.tops:
    if t.isWidget and t.widgetName == defName:
      return (true, t.nif)

const DefFragmentKinds* = {DefParamName, DefParamType, DefParamDefault,
  DefReturn, DefCategory, DefEmits, DefHandlerBody}

proc defFieldEdit(m: var EditorModel; ui: var EditorUiState;
                  edit: InspectorEdit): string =
  ## one structural fragment edit from the code-form (debounced field)
  let (found, top0) = defTopNif(m, ui.defName)
  if not found:
    return "definition not found: " & ui.defName
  var cand = top0
  let v = widgetDefView(top0)
  var err = ""
  case edit.key.kind
  of DefParamName, DefParamType, DefParamDefault:
    var idx = -1
    for i, p in v.params:
      if p.name == edit.key.name: idx = i
    if idx < 0:
      return "parameter " & edit.key.name & " not found"
    case edit.key.kind
    of DefParamName: err = setDefParamName(cand, idx, edit.value)
    of DefParamType: err = setDefParamType(cand, idx, edit.value)
    else: err = setDefParamDefault(cand, idx, edit.value)
  of DefReturn:
    err = setDefReturn(cand, edit.value)
  of DefCategory:
    err = setDefFeatures(cand, v.features, edit.value)
  of DefEmits:
    var stmtIdx = -1
    try: stmtIdx = parseInt(edit.key.name)
    except ValueError: discard
    err = setDefEmitsText(cand, stmtIdx, edit.value)
  of DefHandlerBody:
    err = setDefHandlerBody(cand, edit.key.name, edit.value)
  else:
    err = "unsupported definition field"
  if err.len > 0: return err
  let verr = validateDefCandidate(cand, ui.defName)
  if verr.len > 0: return verr
  commitDefCandidate(m, ui.defName, cand)

proc applyDefCandidate*(m: var EditorModel; ui: var EditorUiState;
                        candidate: NifNode): string =
  ## validate + commit a structural definition edit made by a button
  ## (add/remove param, feature toggle, insert emits/handler/stmt);
  ## "" on success, error text otherwise (doc untouched)
  let verr = validateDefCandidate(candidate, ui.defName)
  if verr.len > 0: return verr
  let cerr = commitDefCandidate(m, ui.defName, candidate)
  if cerr.len > 0: return cerr
  refreshFlat(m)
  loadCallFields(m, ui, preserveRejected = true)
  bump(m)
  ""
proc createWidgetDef*(m: var EditorModel; ui: var EditorUiState;
                      name: string): string =
  ## append a skeleton widget definition to the active document,
  ## select it, and open its Source tab (code-form). Empty string on success.
  let nm = name.strip()
  if nm.len == 0:
    return "widget name is required"
  if nm in m.projectWidgets:
    return "a widget named " & nm & " already exists in this project"
  let (node, err) = makeWidgetDef(nm)
  if err.len > 0:
    return err
  m.doc.tops.add TopNode(nif: node, dirty: true)
  classifyDoc(m.doc)
  let idx = m.doc.tops.len - 1
  discard commitDoc(m)
  rebuildDefs(m)
  refreshKnown(m)
  selectTop(m, ui, idx)
  setPreviewWidget(m, nm)
  ui.inspTab := 3
  ui.defRaw := false
  ui.defFormOpen := ""
  ui.defFormAnchor := ""
  m.status = "created widget " & nm
  bump(m)
  ""

proc editCall(m: EditorModel; el: var UiElem; edit: InspectorEdit): string =
  let (key, text) = edit
  case key.kind
  of Prop:
    for prop in callProperties(m, el):
      if prop.spec.name == key.name:
        let value = propertyValue(prop.kind, text)
        if value.tag != "empty":
          setProperty(el, prop, value)
          return ""
        break
    "property " & key.name & " rejected: invalid value"
  of Event:
    let (ok, errors) = setEventBody(el, key.name, text)
    if ok: "" else: "event " & key.name & " rejected: " & errors.join("; ")
  of Call:
    let (root, errors) = nimToNif(text, "call.nim")
    if errors.len > 0:
      return "call source rejected: " & errors.join("; ")
    if root.children.len != 1:
      return "call source rejected: expected one widget call"
    let Replacement = classifyOne(root.children[0], m.knownWidgets)
    if not Replacement.isCall:
      return "call source rejected: expected a widget call"
    el = Replacement
    ""
  of Definition, DefParamName, DefParamType, DefParamDefault,
      DefReturn, DefCategory, DefEmits, DefHandlerBody:
    doAssert false ## definition fragments dispatch in defFieldEdit
    ""

proc editDefinition(m: var EditorModel; edit: InspectorEdit): string =
  let defName = edit.key.name
  let fileIdx = m.defFileOf.getOrDefault(defName, -1)
  if fileIdx < 0:
    return "definition of " & defName & " is read-only"
  let (root, errors) = nimToNif(edit.value, defName & ".nim")
  if errors.len > 0:
    return "definition rejected: " & errors.join("; ")
  if root.children.len != 1:
    return "definition rejected: expected one widget definition"
  let info = widgetHeadInfo(root.children[0])
  if not info.isWidget or info.name != defName:
    return "definition rejected: must define widget " & defName
  commitDefCandidate(m, defName, root.children[0])

proc ensurePoolBoolInit(m: var EditorModel) =
  ## pool-bool checkbox edits rewrite calls to uisnapVarBoolInit(...);
  ## projects forged before that helper existed get it injected into
  ## the file holding the uisnapVar* pools, right after uisnapVarBool
  var needs = false
  for f in m.files:
    if "uisnapVarBoolInit(" in renderDoc(f.doc):
      needs = true
      break
  if not needs:
    return
  for f in m.files:
    if "proc uisnapVarBoolInit" in renderDoc(f.doc):
      return
  let (root, errors) = nimToNif(boolInitHelperSource, "pool.nim")
  if errors.len > 0 or root.children.len == 0:
    return
  for i in 0 ..< m.files.len:
    if "proc uisnapVarBool(" notin renderDoc(m.files[i].doc):
      continue
    var at = -1
    for ti, t in m.files[i].doc.tops:
      if "proc uisnapVarBool(" in nifToNim(t.nif):
        at = ti
        break
    if at < 0:
      return
    var inserted = 0
    for j in countdown(root.children.len - 1, 0):
      m.files[i].doc.tops.insert(
        TopNode(nif: root.children[j], dirty: true), at + 1)
      inc inserted
    if i == m.activeFile:
      m.doc = m.files[i].doc
      if at < m.selectedTop.value:
        m.selectedTop := m.selectedTop.value + inserted
    if m.projectRoot.len > 0:
      try:
        saveDoc(m.files[i].doc, m.files[i].path)
      except CatchableError as err:
        m.status = "pool helper save failed: " & err.msg
    else:
      m.previewDirty = true
    return

proc applyInspectorEdits*(m: var EditorModel; ui: var EditorUiState;
                          edits: openArray[InspectorEdit]) =
  if edits.len == 0:
    return
  var (hasWidget, w) = selectedWidget(m)
  var callChanged, changed: bool
  var failures: seq[string]
  template commitCall() =
    if callChanged:
      commitWidget(m.doc, w)
      discard commitDoc(m)
      callChanged = false
  for edit in edits:
    var error: string
    if edit.key.kind == Definition or edit.key.kind in DefFragmentKinds:
      commitCall()
      if edit.key.kind == Definition:
        error = editDefinition(m, edit)
      else:
        error = defFieldEdit(m, ui, edit)
      (hasWidget, w) = selectedWidget(m)
    elif hasWidget:
      let el = selectedElem(m, w)
      if el != nil:
        error = editCall(m, el[], edit)
        callChanged = callChanged or error.len == 0
      else:
        error = "no call selected"
    else:
      error = "no widget selected"
    if error.len == 0:
      changed = true
      ui.rejectedEdits.del(edit.key)
    else:
      failures.add error
      ui.rejectedEdits[edit.key] = edit.value
  commitCall()
  if changed:
    ensurePoolBoolInit(m)
    refreshFlat(m)
    loadCallFields(m, ui, preserveRejected = true)
  if failures.len > 0:
    m.status = failures.join("; ")
  elif not (m.dirty and m.projectRoot.len > 0):
    m.status = "Changes applied"
  bump(m)

proc applyPropNamed*(m: var EditorModel; ui: var EditorUiState;
                     propName, propText: string) =
  applyInspectorEdits(m, ui, [((Prop, propName), propText)])

proc applyEventNamed*(m: var EditorModel; ui: var EditorUiState;
                      eventName, bodyText: string) =
  applyInspectorEdits(m, ui, [((Event, eventName), bodyText)])

proc applyProp*(m: var EditorModel; ui: var EditorUiState) =
  applyPropNamed(m, ui, ui.propName.value, ui.propValue.value)

proc applyEvent*(m: var EditorModel; ui: var EditorUiState) =
  applyEventNamed(m, ui, ui.eventName.value, ui.eventBody.value)

proc ensureChildSlot(e: var UiElem) =
  if not e.isCall:
    return
  for i, c in e.nif.children:
    if i > 0 and c.tag in ["bracket", "stmts"]:
      return
  e.nif.children.add NifNode(tag: "stmts", children: @[])
  case e:
  of Call(_, _, fromBracket):
    fromBracket = false
  else:
    discard

proc snippetNode(src: string): NifNode =
  let (root, errors) = nimToNif(src, "snippet.nim")
  if errors.len > 0 or root.children.len == 0:
    return identNode("discard")
  root.children[0]

proc defaultTextFor(name, param: string): string =
  let p = param.toLowerAscii()
  if p in ["label", "text", "title", "caption", "placeholder"]:
    "New " & name
  else:
    "new " & name

proc varHelperFor(typ: string): string =
  ## generated-project pool helper returning a var slot for a var param
  var t = typ.strip()
  if t.startsWith("var "):
    t = t[4 ..^ 1].strip()
  case t
  of "bool": "uisnapVarBool"
  of "int": "uisnapVarInt"
  of "float": "uisnapVarFloat"
  of "float32": "uisnapVarFloat32"
  of "string": "uisnapVarString"
  of "Color": "uisnapVarColor"
  of "ScrollPosition": "uisnapVarScrollPosition"
  of "TreeEditorState": "uisnapVarTreeEditorState"
  of "Palette": "uisnapVarPalette"
  of "Selection": "uisnapVarSelection"
  of "seq[string]": "uisnapVarSeqString"
  of "TreeDragState": "uisnapVarTreeDragState"
  else: "uisnapVar" & t.replace("[", "").replace("]", "").replace(" ", "")

proc modelArgument(m: EditorModel; params: openArray[UiParam];
                   name, typ: string): string =
  var inner = typ.strip()
  let mutable = inner.startsWith("var ")
  inner.removePrefix("var ")
  var known = false
  for model in m.projectTypes:
    if model.isModel and normalizedIdent(model.name) == normalizedIdent(inner):
      known = true
      break
  if not known:
    return ""
  for param in params:
    var candidate = param.typeText.strip()
    if mutable and not candidate.startsWith("var "):
      continue
    candidate.removePrefix("var ")
    if normalizedIdent(candidate) != normalizedIdent(inner):
      continue
    if param.name == name:
      return param.name
    if result.len == 0 or inner == "AppState" and param.name == "appState":
      result = param.name

proc makeInsertElem(m: var EditorModel; name: string;
                    enclosing: openArray[UiParam]): UiElem =
  var args: seq[NifNode]
  var childFromBracket = false
  ## Row/Column generate in block form: the children param is bound
  ## by the trailing block, never a [...] argument (see doc.nim)
  let isRowColumn = name in RowColumnNames
  let (found, entry) = findWidget(name)
  type PInfo = tuple[name, typ: string, hasDefault, isVar: bool]
  var infos: seq[PInfo]
  if found:
    for p in entry.params:
      if p.isSlot:
        continue
      if p.injected and p.name != "id":
        continue
      infos.add (name: p.name, typ: p.typ, hasDefault: p.hasDefault,
        isVar: p.typ.startsWith("var "))
  else:
    for p in projectWidgetParams(m, name):
      infos.add (name: p.name, typ: p.typeText,
        hasDefault: p.hasDefault or p.defaultText.len > 0, isVar: false)
  for info in infos:
    if isRowColumn and info.name == "children":
      continue ## bound by the trailing block below
    if info.name == "id":
      args.add treeNode("vv", identNode("id"),
        treeNode("call", identNode("widgetId"),
          strLitNode("uisnap/" & $m.nextId & "-" & name.toLowerAscii())))
      inc m.nextId
      continue
    if info.hasDefault:
      continue
    ## every value arg is named: positional binding breaks when
    ## has-default params are skipped before later params (Table's
    ## selected/RowHeight sit between scrollY and headerCell), and
    ## the widget template binds named args by name regardless.
    ## The children bracket stays positional: doc children parsing
    ## (and ensureChildSlot) keys off a direct bracket child.
    template named(value: NifNode): NifNode =
      treeNode("vv", identNode(info.name), value)
    let binding = modelArgument(m, enclosing, info.name, info.typ)
    if binding.len > 0:
      args.add named(identNode(binding))
      continue
    if info.isVar:
      args.add named(snippetNode(varHelperFor(info.typ) &
        "(" & $m.varSlot & ")"))
      inc m.varSlot
      continue
    let typ = info.typ.strip()
    if typ == "string":
      args.add named(strLitNode(defaultTextFor(name, info.name)))
    elif typ in ["int", "int32", "int64", "uint", "uint32"]:
      args.add named(intLitNode(0))
    elif typ in ["float", "float32", "float64"]:
      args.add named(floatLitNode(0.0))
    elif typ == "bool":
      args.add named(boolLitNode(false))
    elif typ == "openArray[WidgetNode]" and not childFromBracket:
      args.add NifNode(tag: "bracket")
      childFromBracket = true
    elif typ.startsWith("openArray[") and typ.endsWith("]"):
      let itemType = typ["openArray[".len ..< typ.high]
      args.add named(snippetNode("default(seq[" & itemType & "])"))
    elif typ.len > 0:
      args.add named(snippetNode("default(" & typ & ")"))
    else:
      args.add named(strLitNode(defaultTextFor(name, info.name)))
  var children = @[identNode(name)]
  children.add args
  if isRowColumn:
    children.add NifNode(tag: "stmts")
  Call(nif: NifNode(tag: "call", children: children),
    callName: name, childFromBracket: childFromBracket)

proc effectiveParentPath(m: EditorModel; w: UiWidget): seq[int] =
  let sel = m.selectedPath.value
  if sel.len > 0:
    let (exists, elem) = elemAtSafe(w, sel)
    if exists:
      if elem.isCall and isContainerName(m, elem.callNameOf):
        return sel
      return sel[0 .. ^2]
  if w.body.len > 0 and w.body[0].isCall and
      isContainerName(m, w.body[0].callNameOf):
    return @[0]
  @[]

proc insertWidgetAtPath*(m: var EditorModel; ui: var EditorUiState;
                             widgetName: string; parentPath: seq[int];
                             index: int) =
  ## insert into the children of parentPath (empty = widget body) at
  ## index (clamped), select the new call
  let (okw, w0) = selectedWidget(m)
  if not okw:
    m.status = "select a widget first, then insert from the gallery"
    bump(m)
    return
  var w = w0
  let newElem = makeInsertElem(m, widgetName, w.params)
  var childIndex = 0
  var parentName = w.name
  if parentPath.len == 0:
    childIndex = clamp(index, 0, w.body.len)
    w.body.insert(newElem, childIndex)
  else:
    let parent = elemAt(w.body[parentPath[0]], parentPath[1 .. ^1])
    doAssert parent[].isCall
    ensureChildSlot(parent[])
    parentName = parent[].callNameOf
    case parent[]:
    of Call(_, children, _):
      childIndex = clamp(index, 0, children.len)
      children.insert(newElem, childIndex)
    else:
      discard
  commitWidget(m.doc, w)
  discard commitDoc(m)
  m.selectedPath := parentPath & childIndex
  ui.defName = ""
  refreshFlat(m)
  loadCallFields(m, ui)
  m.status = "inserted " & widgetName & " into " & parentName
  bump(m)

proc insertChild*(m: var EditorModel; ui: var EditorUiState; widgetName: string) =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    m.status = "select a widget first, then insert from the gallery"
    bump(m)
    return
  var w = widgetView(m.doc, idx, m.knownWidgets)
  let parentPath = effectiveParentPath(m, w)
  var index = w.body.len
  if parentPath.len != 0:
    let parentEl = elemAt(w.body[parentPath[0]], parentPath[1 .. ^1])
    case parentEl[]:
    of Call(_, children, _):
      index = children.len
    else:
      discard
  insertWidgetAtPath(m, ui, widgetName, parentPath, index)

proc insertOntoTreeRow*(m: var EditorModel; ui: var EditorUiState;
                        widgetName: string; targetPath: seq[int]) =
  ## drop target: a container row adopts the widget as its last
  ## child; any other row gains it as the next sibling
  let (okw, w0) = selectedWidget(m)
  if not okw or targetPath.len == 0:
    return
  var w = w0
  let (exists, elem) = elemAtSafe(w, targetPath)
  if not exists:
    return
  var childCount = 0
  case elem:
  of Call(_, children, _):
    childCount = children.len
  else:
    discard
  if elem.isCall and isContainerName(m, elem.callNameOf):
    insertWidgetAtPath(m, ui, widgetName, targetPath, childCount)
  else:
    insertWidgetAtPath(m, ui, widgetName,
      targetPath[0 ..< targetPath.len - 1], targetPath[^1] + 1)

proc moveChildTo*(m: var EditorModel; ui: var EditorUiState;
                  parentPath: seq[int]; fromIndex, toIndex: int) =
  ## reorder one child of parentPath (empty = widget body) to its
  ## final index toIndex; selection inside the moved subtree follows
  let (okw, w0) = selectedWidget(m)
  if not okw:
    return
  var w = w0
  var item: UiElem
  if parentPath.len == 0:
    if fromIndex notin 0 ..< w.body.len or
        toIndex notin 0 ..< w.body.len or fromIndex == toIndex:
      return
    item = w.body[fromIndex]
    w.body.delete(fromIndex)
    w.body.insert(item, toIndex)
  else:
    let parent = elemAt(w.body[parentPath[0]], parentPath[1 .. ^1])
    case parent[]:
    of Call(_, children, _):
      if fromIndex notin 0 ..< children.len or
          toIndex notin 0 ..< children.len or fromIndex == toIndex:
        return
      item = children[fromIndex]
      children.delete(fromIndex)
      children.insert(item, toIndex)
    else:
      return
  commitWidget(m.doc, w)
  discard commitDoc(m)
  let sel = m.selectedPath.value
  if sel.len > parentPath.len and
      sel[0 ..< parentPath.len] == parentPath:
    let idx = sel[parentPath.len]
    var adjusted = idx
    if idx == fromIndex:
      adjusted = toIndex
    elif fromIndex < idx and idx <= toIndex:
      adjusted = idx - 1
    elif toIndex <= idx and idx < fromIndex:
      adjusted = idx + 1
    if adjusted != idx:
      m.selectedPath := parentPath & adjusted &
        sel[parentPath.len + 1 .. ^1]
  ui.defName = ""
  refreshFlat(m)
  loadCallFields(m, ui)
  m.status = "moved " & (if item.isCall: item.callNameOf else: "widget")
  bump(m)

proc isProtectedBase(m: EditorModel; path: seq[int]): bool =
  if path != @[0]:
    return false
  let idx = m.selectedTop.value
  idx >= 0 and idx < m.doc.tops.len and m.doc.tops[idx].isWidget and
    m.doc.tops[idx].widgetName == "RootView"

proc moveOntoTreeRow*(m: var EditorModel; ui: var EditorUiState;
                      sourcePath, targetPath: seq[int]) =
  let (okw, w0) = selectedWidget(m)
  if not okw or sourcePath.len == 0 or targetPath.len == 0 or
      isProtectedBase(m, sourcePath):
    return
  let sourceParent = sourcePath[0 ..< sourcePath.len - 1]
  if targetPath == sourceParent or
      (targetPath.len >= sourcePath.len and targetPath[0 ..< sourcePath.len] == sourcePath):
    return
  var w = w0
  let (sourceExists, source) = elemAtSafe(w, sourcePath)
  let (targetExists, target) = elemAtSafe(w, targetPath)
  if not sourceExists or not source.isCall or not targetExists or
      not target.isCall or not isContainerName(m, target.callNameOf):
    return

  if sourceParent.len == 0:
    w.body.delete(sourcePath[^1])
  else:
    let sp = elemAt(w.body[sourceParent[0]], sourceParent[1 .. ^1])
    case sp[]:
    of Call(_, children, _):
      children.delete(sourcePath[^1])
    else:
      discard
  # Removing a sibling can shift the destination or one of its ancestors.
  var movedTarget = targetPath
  let depth = sourceParent.len
  if targetPath.len > depth and targetPath[0 ..< depth] == sourceParent and
      targetPath[depth] > sourcePath[^1]:
    dec movedTarget[depth]
  let parent = elemAt(w.body[movedTarget[0]], movedTarget[1 .. ^1])
  ensureChildSlot(parent[])
  var index = 0
  case parent[]:
  of Call(_, children, _):
    index = children.len
    children.add source
  else:
    discard
  commitWidget(m.doc, w)
  discard commitDoc(m)
  m.selectedPath := movedTarget & index
  ui.defName = ""
  refreshFlat(m)
  loadCallFields(m, ui)
  m.status = "moved " & source.callNameOf & " into " & target.callNameOf
  bump(m)

proc deleteSelected*(m: var EditorModel; ui: var EditorUiState) =
  let (okw, w0) = selectedWidget(m)
  if not okw:
    m.status = "no widget selected"
    bump(m)
    return
  var w = w0
  let sel = m.selectedPath.value
  let (exists, _) = elemAtSafe(w, sel)
  if not exists:
    m.status = "nothing selected to delete"
    bump(m)
    return
  if isProtectedBase(m, sel):
    m.status = "base container cannot be deleted"
    bump(m)
    return
  if sel.len == 1:
    w.body.delete(sel[0])
  else:
    let parent = elemAt(w.body[sel[0]], sel[1 .. ^2])
    case parent[]:
    of Call(_, children, _):
      children.delete(sel[^1])
    else:
      discard
  commitWidget(m.doc, w)
  discard commitDoc(m)
  m.selectedPath := sel[0 .. ^2]
  refreshFlat(m)
  loadCallFields(m, ui)
  m.status = "deleted"
  bump(m)

proc moveSelected*(m: var EditorModel; ui: var EditorUiState; dir: int) =
  let (okw, w0) = selectedWidget(m)
  if not okw:
    return
  var w = w0
  let sel = m.selectedPath.value
  let (exists, _) = elemAtSafe(w, sel)
  if not exists or sel.len == 0:
    return
  let last = sel[^1]
  let target = last + dir
  if sel.len == 1:
    if target < 0 or target >= w.body.len:
      return
    swap(w.body[last], w.body[target])
  else:
    let parent = elemAt(w.body[sel[0]], sel[1 .. ^2])
    case parent[]:
    of Call(_, children, _):
      if target < 0 or target >= children.len:
        return
      swap(children[last], children[target])
    else:
      return
  commitWidget(m.doc, w)
  discard commitDoc(m)
  var np = sel
  np[^1] = target
  m.selectedPath := np
  refreshFlat(m)
  loadCallFields(m, ui)
  bump(m)

proc applyRawTop*(m: var EditorModel; ui: var EditorUiState) =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len:
    m.status = "no top-level node selected"
    return
  let (root, errors) = nimToNif(ui.rawText.value, "raw.nim")
  if errors.len > 0 or root.children.len == 0:
    m.status = "raw rejected: " & (if errors.len > 0: errors.join("; ") else: "empty")
    return
  m.doc.tops[idx].nif = root.children[0]
  m.doc.tops[idx].dirty = true
  classifyDoc(m.doc)
  discard commitDoc(m)
  refreshKnown(m)
  m.status = "raw nim applied at top " & $idx
  selectTop(m, ui, idx)
  bump(m)
