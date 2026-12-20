## Edit operations on classified doc views. Raw Nim text enters through
## snippet parsing (setPropText / setEventBody); an unparseable snippet
## leaves the node untouched and returns false with diagnostics.

import std/[strutils]
import ./nimnif/nimnif
import ./doc

proc snippetFirst(src: string): tuple[node: NifNode, errors: seq[string]] =
  ## first statement of a snippet, for expression-valued props
  let (root, errors) = nimToNif(src, "snippet.nim")
  if errors.len > 0 or root.children.len == 0:
    return (NifNode(tag: "empty"), errors)
  var node = root.children[0]
  if node.tag in ["vv", "kv"] and node.children.len >= 2:
    node = node.children[1] ## user typed `name = value`; keep the value
  (node, errors)

proc snippetStmts(src: string): tuple[stmts: NifNode, errors: seq[string]] =
  let (root, errors) = nimToNif(src, "snippet.nim")
  if errors.len > 0:
    return (NifNode(tag: "empty"), errors)
  (root, errors)

proc trailingIdx(e: UiElem): int =
  for i in countdown(e.nif.children.len - 1, 0):
    if i > 0 and e.nif.children[i].tag == "stmts":
      return i
  -1

proc setProp*(e: var UiElem; name: string; value: NifNode) =
  doAssert e.kind == ueCall
  for i, c in e.nif.children:
    if i > 0 and c.tag in ["vv", "kv"] and c.children.len >= 2 and
        c.children[0].tag == "ident" and c.children[0].atom == name:
      e.nif.children[i].children[1] = value
      return
  let kv = treeNode("vv", identNode(name), value)
  let t = trailingIdx(e)
  if t >= 0:
    e.nif.children.insert(kv, t)
  else:
    e.nif.children.add kv

proc setPropText*(e: var UiElem; name, text: string): tuple[ok: bool, errors: seq[string]] =
  let (node, errors) = snippetFirst(text)
  if errors.len > 0:
    return (false, errors)
  setProp(e, name, node)
  (true, @[])

proc getProp*(e: UiElem; name: string): tuple[found: bool, value: NifNode] =
  for c in e.nif.children:
    if c.tag in ["vv", "kv"] and c.children.len >= 2 and
        c.children[0].tag == "ident" and c.children[0].atom == name:
      return (true, c.children[1])
  (false, NifNode(tag: "empty"))

proc setEventBody*(e: var UiElem; event, bodyText: string):
    tuple[ok: bool, errors: seq[string]] =
  ## replace (or create) an `event <event>: <body>` handler in the
  ## call's trailing block; bodyText is plain Nim statements
  doAssert e.kind == ueCall
  let (stmts, errors) = snippetStmts(bodyText)
  if errors.len > 0:
    return (false, errors)
  var t = trailingIdx(e)
  if t < 0:
    e.nif.children.add NifNode(tag: "stmts")
    t = e.nif.children.len - 1
  for i, s in e.nif.children[t].children:
    if isCallShaped(s) == "event" and s.children.len >= 3 and
        s.children[1].atom == event:
      e.nif.children[t].children[i].children[2] = stmts
      return (true, @[])
  let ev = treeNode("cmd", identNode("event"), identNode(event), stmts)
  e.nif.children[t].children.add ev
  (true, @[])

proc makeWidgetCall*(name: string; args: varargs[NifNode]): UiElem =
  UiElem(kind: ueCall, nif: callNode(name, args), callName: name)

proc insertElem*(w: var UiWidget; pos: int; e: UiElem) =
  w.body.insert(e, pos)

proc appendElem*(w: var UiWidget; e: UiElem) =
  w.body.add e

proc removeElem*(w: var UiWidget; pos: int) =
  w.body.delete(pos)

proc renderDoc*(doc: Doc): string =
  ## untouched tops splice byte-exact original text; dirty tops render
  result = doc.emptySource
  for t in doc.tops:
    if t.dirty:
      ## wrap in a stmts node: rendering a bare command top makes the
      ## renderer emit "do:" for its body, which widget macro heads
      ## reject on reparse; in a stmtlist it emits ":" as written
      let wrapped = NifNode(tag: "stmts", children: @[t.nif])
      let rendered = nifToNim(wrapped).strip(leading = true, trailing = false)
      result.add rendered
      if result.len == 0 or result[^1] != '\n':
        result.add '\n'
    else:
      result.add t.srcText

proc saveDoc*(doc: Doc; path: string) =
  writeFile(path, renderDoc(doc))