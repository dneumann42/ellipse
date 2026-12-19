## read-only lookups into the model: selected widget/elem by path,
## project-widget params, explicit widget ids. No mutation beyond
## selection-normalising helpers in selection.nim.

import std/[strutils, tables]
import ellipse/ui/widgets
import ellipse/uisnap/uisnap
import ./types

proc elemAt*(e: var UiElem; path: seq[int]): ptr UiElem =
  if path.len == 0:
    return addr e
  doAssert e.kind == ueCall
  elemAt(e.children[path[0]], path[1 .. ^1])

proc elemAtSafe*(w: UiWidget; path: seq[int]): tuple[ok: bool, elem: UiElem] =
  if path.len == 0 or path[0] < 0 or path[0] >= w.body.len:
    return (false, UiElem(kind: ueRaw, nif: emptyNode()))
  result = (true, w.body[path[0]])
  for idx in path[1 .. ^1]:
    if result.elem.kind != ueCall or idx < 0 or
        idx >= result.elem.children.len:
      return (false, UiElem(kind: ueRaw, nif: emptyNode()))
    result = (true, result.elem.children[idx])

proc selectedWidget*(m: EditorModel): tuple[ok: bool, w: UiWidget] =
  let idx = m.selectedTop.value
  if idx < 0 or idx >= m.doc.tops.len or not m.doc.tops[idx].isWidget:
    return (false, UiWidget())
  (true, widgetView(m.doc, idx, m.knownWidgets))

proc selectedElem*(m: var EditorModel; w: var UiWidget): ptr UiElem =
  let sp = m.selectedPath.value
  if sp.len > 0:
    let (ok, _) = elemAtSafe(w, sp)
    if ok:
      return elemAt(w.body[sp[0]], sp[1 .. ^1])
  let ci = m.selectedCall.value
  if ci < 0 or ci >= m.flatCalls.len:
    return nil
  let path = m.flatCalls[ci].path
  elemAt(w.body[path[0]], path[1 .. ^1])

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

proc explicitIdOf*(el: UiElem): string =
  ## the widgetId("...") text on a call, or "" when it has none
  if el.kind != ueCall:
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
