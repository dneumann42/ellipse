## read-only lookups into the model: selected widget/elem by path,
## project-widget params, explicit widget ids. No mutation beyond
## selection-normalising helpers in selection.nim.

import std/[hashes, strutils, tables]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./types

proc elemAt*(e: var UiElem; path: seq[int]): ptr UiElem =
  if path.len == 0:
    return addr e
  case e:
  of Call(_, children, _):
    result = elemAt(children[path[0]], path[1 .. ^1])
  else:
    doAssert false
    result = addr e

proc elemAtSafe*(w: UiWidget; path: seq[int]): tuple[ok: bool, elem: UiElem] =
  if path.len == 0 or path[0] < 0 or path[0] >= w.body.len:
    return (false, Raw(nif: emptyNode()))
  result = (true, w.body[path[0]])
  for idx in path[1 .. ^1]:
    case result.elem:
    of Call(_, children, _):
      if idx < 0 or idx >= children.len:
        return (false, Raw(nif: emptyNode()))
      result = (true, children[idx])
    else:
      return (false, Raw(nif: emptyNode()))

proc selectedWidget*(m: EditorModel): tuple[ok: bool, w: UiWidget] =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    return (false, UiWidget())
  (true, widgetView(m.doc, idx, m.knownWidgets))

proc selectedElem*(m: var EditorModel; w: var UiWidget): ptr UiElem =
  let sp = m.selectedPath.value
  if sp.len > 0:
    let (ok, elem) = elemAtSafe(w, sp)
    if ok and (case elem: of Call: true else: false):
      return elemAt(w.body[sp[0]], sp[1 .. ^1])

proc stmtsText*(n: NifNode): string =
  var parts: seq[string]
  for c in n.children:
    parts.add nifToNim(c).strip()
  parts.join("\n")

proc projectWidgetParams*(m: EditorModel; name: string): seq[UiParam] =
  let fileIdx = m.defFileOf.getOrDefault(name, -1)
  if fileIdx < 0 or fileIdx >= m.files.len:
    return
  let d = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
  for i, t in d.tops:
    if t.isWidget and t.widgetName == name:
      let w = widgetView(d, i, m.knownWidgets)
      return w.params

proc previewWidgetView*(m: EditorModel): tuple[ok: bool, w: UiWidget] =
  ## the widget the canvas renders (previewWidget, else RootView):
  ## the server harness point at it, so the optimistic canvas must
  ## render the same widget even when another top is selected
  let name = if m.previewWidget.value.len > 0: m.previewWidget.value
    else: "RootView"
  let fileIdx = m.defFileOf.getOrDefault(name, -1)
  if fileIdx < 0 or fileIdx >= m.files.len:
    return
  let d = if fileIdx == m.activeFile: m.doc else: m.files[fileIdx].doc
  for i, t in d.tops:
    if t.isWidget and t.widgetName == name:
      return (true, widgetView(d, i, m.knownWidgets))

proc defsHash*(m: EditorModel): uint64 =
  ## fingerprint of every widget definition head (name, params,
  ## features). The optimistic canvas is only honest while this
  ## matches the fingerprint of the last successfully built
  ## generation: creating/renaming a widget or changing a signature
  ## forces a full reload, while body edits do not — the preview
  ## widget's body is rendered faithfully from the doc, and other
  ## defs' bodies are never expanded optimistically.
  var h: uint64 = 1469598103934665603'u64
  for i, f in m.files:
    let d = if i == m.activeFile: m.doc else: f.doc
    for t in d.tops:
      if t.isWidget:
        let head = if t.nif.children.len > 1: t.nif.children[1]
          else: emptyNode()
        h = (h xor cast[uint64](hash(t.widgetName))) * 1099511628211'u64
        h = (h xor cast[uint64](hash(nifToNim(head)))) * 1099511628211'u64
  if h == 0: 1'u64 else: h

proc explicitIdOf*(el: UiElem): string =
  ## the widgetId("...") text on a call, or "" when it has none
  case el:
  of Call:
    discard
  else:
    return ""
  for i, c in el.nif.children:
    if i == 0:
      continue
    if c.tag in ["vv", "kv"] and c.children.len >= 2 and
        c.children[0].tag == "ident" and c.children[0].atom == "id":
      let v = c.children[1]
      if isCallShaped(v) == "widgetId" and v.children.len >= 2 and
        v.children[1].tag == "strlit":
        return v.children[1].atom
      if v.tag == "strlit":
        return v.atom
    if isCallShaped(c) == "widgetId" and c.children.len >= 2 and
        c.children[1].tag == "strlit":
      return c.children[1].atom
  ""

proc elemMapId*(el: UiElem; path: seq[int]): string =
  ## selection-map id for a call at path in the preview widget
  ## body: its explicit widgetId, else the path-based display id.
  ## One scheme shared by the optimistic renderer (boxes carry it
  ## via their id params), the selection map (collectMap), and the
  ## preview-copy injection (renderDocPreview), so a widget
  ## resolves identically in both renderers
  let explicit = explicitIdOf(el)
  if explicit.len > 0:
    return explicit
  var parts: seq[string]
  for i in path:
    parts.add $i
  var cn = ""
  case el:
  of Call(name, _, _):
    cn = name
  else:
    discard
  "uisnap-opt/" & parts.join("/") & "/" & cn.toLowerAscii()
