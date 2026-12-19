## document edits: insert/delete/move calls, apply prop/event/source
## edits. Every edit validates as Nim first; invalid input leaves the
## doc untouched. Scratch edits stay in memory until an explicit save.

import std/strutils
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./[types, lookup, inspector, catalog, selection, properties]

proc commitDoc*(m: var EditorModel): bool =
  ## sync the working doc into the project file table. In project
  ## mode edits autosave and trigger hotload. Scratch edits only
  ## invalidate the disposable preview.
  if m.files.len > 0 and m.activeFile >= 0 and m.activeFile < m.files.len:
    m.files[m.activeFile].doc = m.doc
  m.dirty = true
  m.mapDirty = true
  if m.isScratch:
    m.previewDirty = true
  if m.projectRoot.len > 0:
    try:
      saveDoc(m.doc, m.path.value)
      m.dirty = false
    except CatchableError as err:
      m.status = "autosave failed: " & err.msg
  true

proc applyPropNamed*(m: var EditorModel; ui: var EditorUiState;
                     propName, propText: string) =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    m.status = "no widget selected"
    bump(m)
    return
  var w = widgetView(m.doc, idx, m.knownWidgets)
  let el = selectedElem(m, w)
  if el == nil:
    m.status = "no call selected"
    bump(m)
    return
  for prop in callProperties(m, el[]):
    if prop.spec.name != propName:
      continue
    let value = propertyValue(prop.kind, propText)
    if value.tag == "empty":
      break
    setProperty(el[], prop, value)
    commitWidget(m.doc, w)
    discard commitDoc(m)
    m.status = "prop " & propName & " applied"
    refreshFlat(m)
    loadCallFields(m, ui)
    bump(m)
    return
  m.status = "prop rejected: invalid value for " & propName
  bump(m)

proc applyEventNamed*(m: var EditorModel; ui: var EditorUiState;
                      eventName, bodyText: string) =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    m.status = "no widget selected"
    bump(m)
    return
  var w = widgetView(m.doc, idx, m.knownWidgets)
  let el = selectedElem(m, w)
  if el == nil:
    m.status = "no call selected"
    bump(m)
    return
  let (ok, errors) = setEventBody(el[], eventName, bodyText)
  if not ok:
    m.status = "event rejected: " & errors.join("; ")
    bump(m)
    return
  commitWidget(m.doc, w)
  discard commitDoc(m)
  m.status = "event " & eventName & " applied"
  refreshFlat(m)
  loadCallFields(m, ui)
  bump(m)

proc applyProp*(m: var EditorModel; ui: var EditorUiState) =
  applyPropNamed(m, ui, ui.propName.value, ui.propValue.value)

proc applyEvent*(m: var EditorModel; ui: var EditorUiState) =
  applyEventNamed(m, ui, ui.eventName.value, ui.eventBody.value)

proc ensureChildSlot(e: var UiElem) =
  if e.kind != ueCall:
    return
  for i, c in e.nif.children:
    if i > 0 and c.tag in ["bracket", "stmts"]:
      return
  e.nif.children.add NifNode(tag: "stmts", children: @[])
  e.childFromBracket = false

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

proc makeInsertElem(m: var EditorModel; name: string): UiElem =
  var args: seq[NifNode]
  var childFromBracket = false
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
    if info.name == "id":
      args.add treeNode("vv", identNode("id"),
        treeNode("call", identNode("widgetId"),
          strLitNode("uisnap/" & $m.nextId & "-" & name.toLowerAscii())))
      inc m.nextId
      continue
    if info.hasDefault or info.isVar:
      continue
    let typ = info.typ.strip()
    if typ == "string":
      args.add strLitNode(defaultTextFor(name, info.name))
    elif typ in ["int", "int32", "int64", "uint", "uint32"]:
      args.add intLitNode(0)
    elif typ in ["float", "float32", "float64"]:
      args.add floatLitNode(0.0)
    elif typ == "bool":
      args.add boolLitNode(false)
    elif typ == "openArray[WidgetNode]" and not childFromBracket:
      args.add NifNode(tag: "bracket")
      childFromBracket = true
    elif typ.startsWith("openArray[") and typ.endsWith("]"):
      let itemType = typ["openArray[".len ..< typ.high]
      args.add snippetNode("default(seq[" & itemType & "])")
    elif typ.len > 0:
      args.add snippetNode("default(" & typ & ")")
    else:
      args.add strLitNode(defaultTextFor(name, info.name))
  var children = @[identNode(name)]
  children.add args
  UiElem(kind: ueCall, nif: NifNode(tag: "call", children: children),
    callName: name, childFromBracket: childFromBracket)

proc effectiveParentPath(m: EditorModel; w: UiWidget): seq[int] =
  let sel = m.selectedPath.value
  if sel.len > 0:
    let (exists, elem) = elemAtSafe(w, sel)
    if exists:
      if elem.kind == ueCall and isContainerName(m, elem.callName):
        return sel
      return sel[0 .. ^2]
  if w.body.len > 0 and w.body[0].kind == ueCall and
      isContainerName(m, w.body[0].callName):
    return @[0]
  @[]

proc insertChild*(m: var EditorModel; ui: var EditorUiState; widgetName: string) =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    m.status = "select a widget first, then insert from the gallery"
    bump(m)
    return
  var w = widgetView(m.doc, idx, m.knownWidgets)
  let parentPath = effectiveParentPath(m, w)
  let newElem = makeInsertElem(m, widgetName)
  var childIndex = 0
  var parentName = w.name
  if parentPath.len == 0:
    childIndex = w.body.len
    w.body.add newElem
  else:
    let parent = elemAt(w.body[parentPath[0]], parentPath[1 .. ^1])
    doAssert parent[].kind == ueCall
    ensureChildSlot(parent[])
    parentName = parent[].callName
    childIndex = parent[].children.len
    parent[].children.add newElem
  commitWidget(m.doc, w)
  discard commitDoc(m)
  m.selectedPath := parentPath & childIndex
  ui.defName = ""
  refreshFlat(m)
  loadCallFields(m, ui)
  m.status = "inserted " & widgetName & " into " & parentName
  bump(m)

proc insertFromPalette*(m: var EditorModel; ui: var EditorUiState; widgetName: string) =
  insertChild(m, ui, widgetName)

proc isProtectedBase(m: EditorModel; path: seq[int]): bool =
  if path != @[0]:
    return false
  let idx = m.selectedTop.value
  idx >= 0 and idx < m.doc.tops.len and m.doc.tops[idx].isWidget and
    m.doc.tops[idx].widgetName == "RootView"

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
    parent[].children.delete(sel[^1])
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
    if target < 0 or target >= parent[].children.len:
      return
    swap(parent[].children[last], parent[].children[target])
  commitWidget(m.doc, w)
  discard commitDoc(m)
  var np = sel
  np[^1] = target
  m.selectedPath := np
  refreshFlat(m)
  loadCallFields(m, ui)
  bump(m)

proc applyCallSource*(m: var EditorModel; ui: var EditorUiState) =
  let (okw, w0) = selectedWidget(m)
  if not okw:
    m.status = "no call selected"
    bump(m)
    return
  var w = w0
  let el = selectedElem(m, w)
  if el == nil:
    m.status = "no call selected"
    bump(m)
    return
  let (root, errors) = nimToNif(ui.callSource.value, "call.nim")
  if errors.len > 0 or root.children.len == 0:
    m.status = "call source rejected: " &
      (if errors.len > 0: errors.join("; ") else: "empty")
    bump(m)
    return
  let newElem = classifyOne(root.children[0], m.knownWidgets)
  if newElem.kind != ueCall:
    m.status = "call source rejected: must be a widget call"
    bump(m)
    return
  el[] = newElem
  commitWidget(m.doc, w)
  discard commitDoc(m)
  m.status = "call source applied"
  refreshFlat(m)
  loadCallFields(m, ui)
  bump(m)

proc applyDefSource*(m: var EditorModel; ui: var EditorUiState) =
  let defName = if ui.defName.len > 0: ui.defName
    else:
      let (_, w) = selectedWidget(m)
      if m.selectedPath.value.len > 0:
        let (ok, elem) = elemAtSafe(w, m.selectedPath.value)
        if ok and elem.kind == ueCall: elem.callName else: ""
      else: ""
  if defName.len == 0:
    m.status = "no definition selected"
    bump(m)
    return
  let fileIdx = m.defFileOf.getOrDefault(defName, -1)
  if fileIdx < 0:
    m.status = "definition of " & defName & " is read-only (stdlib)"
    bump(m)
    return
  let (root, errors) = nimToNif(ui.defSource.value, defName & ".nim")
  if errors.len > 0 or root.children.len == 0:
    m.status = "definition rejected: " &
      (if errors.len > 0: errors.join("; ") else: "empty")
    bump(m)
    return
  let info = widgetHeadInfo(root.children[0])
  if not info.isWidget or info.name != defName:
    m.status = "definition rejected: must define widget " & defName
    bump(m)
    return
  switchToFile(m, ui, fileIdx, defName)
  for i, t in m.doc.tops:
    if t.isWidget and t.widgetName == defName:
      m.doc.tops[i].nif = root.children[0]
      m.doc.tops[i].dirty = true
      break
  classifyDoc(m.doc)
  discard commitDoc(m)
  refreshKnown(m)
  m.status = "definition " & defName & " applied"
  for i, t in m.doc.tops:
    if t.isWidget and t.widgetName == defName:
      selectTop(m, ui, i)
      break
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
