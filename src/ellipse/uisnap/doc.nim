## uisnap document model: a parsed Nim file as typed UI nodes + raw nodes.
## NIF (nimnif tree) is the middleman only; views here mutate a stored
## NifNode subtree, untouched tops keep their original source text.

import std/[strutils]
import ./nimnif/nimnif

type
  TopNode* = object
    nif*: NifNode ## the full top-level statement subtree
    srcText*: string ## original source slice, ends with \n unless last line lacks one
    dirty*: bool ## nif edited since parse -> re-render instead of srcText
    isWidget*: bool ## top-level `widget` definition
    widgetName*: string
    category*: string ## declared widget category, "custom" when undeclared

  Doc* = object
    tops*: seq[TopNode]

  UiElemKind* = enum ueRaw, ueCall

  UiElem* = object
    nif*: NifNode ## authoritative subtree; children below are views
    case kind*: UiElemKind
    of ueCall:
      callName*: string
      children*: seq[UiElem] ## classified nested elems (bracket or trailing block)
      childFromBracket*: bool ## children came from a [...] arg, not trailing stmts
    of ueRaw:
      discard

  UiParam* = object
    name*: string
    typeText*: string ## rendered type, "" when inferred from default
    hasDefault*: bool
    defaultText*: string

  UiWidget* = object
    topIndex*: int
    name*: string
    category*: string
    params*: seq[UiParam]
    body*: seq[UiElem]
    wrapNode*: NifNode ## gui.build wrapper node when body was wrapped
      ## (tag "" when the widget body is bare statements)
    wrapIndex*: int ## index of wrapNode in the body stmts (-1 = none)

  UiEvent* = object
    name*: string
    body*: NifNode ## the event handler stmts node

const layoutNames* = ["row", "column", "box", "grid", "stack", "island",
                      "spacer", "layer"]

proc parseDoc*(src: string; filename = "input.nim"):
    tuple[doc: Doc, errors: seq[string]] =
  let (root, errors) = nimToNif(src, filename)
  result.errors = errors
  var lines = src.splitLines()
  let endsNl = src.len == 0 or src[^1] == '\n'
  if endsNl and lines.len > 0 and lines[^1] == "":
    lines.setLen(lines.len - 1) ## splitLines keeps trailing empty segment
  let tops = if root.tag == "stmts": root.children else: @[root]
  for i, t in tops:
    var startLine = t.line
    if startLine < 1: startLine = 1
    if i == 0: startLine = 1
    let endLine = if i + 1 < tops.len and tops[i + 1].line > 1:
                    tops[i + 1].line - 1
                  elif i + 1 < tops.len: startLine
                  else: lines.len
    var text = ""
    for ln in startLine .. min(endLine, lines.len):
      text.add lines[ln - 1] & "\n"
    if i == tops.len - 1 and not endsNl and text.len > 0 and text[^1] == '\n':
      text.setLen(text.len - 1)
    result.doc.tops.add TopNode(nif: t, srcText: text)

proc categoryInPragmas(head: NifNode): string =
  ## first `category = "..."` entry inside any pragmas subtree of head
  for n in walkAll(head):
    if n.tag == "pragmas":
      for e in n.children:
        if e.tag in ["vv", "kv"] and e.children.len >= 2 and
            e.children[0].tag == "ident" and
            e.children[0].atom == "category" and
            e.children[1].tag == "strlit":
          return e.children[1].atom
  ""

proc widgetHeadInfo*(n: NifNode):
    tuple[isWidget: bool, name, category: string, bodyIdx, headNameIdx: int] =
  ## recognize `widget Name(params) -> T {.category = "x", F.}: body`
  ## head may be infix (->), pragmax-wrapped, call or oconst or bare ident
  result.bodyIdx = -1
  result.headNameIdx = -1
  if n.tag != "cmd" or n.children.len < 2 or headIdent(n) != "widget":
    return
  for i in countdown(n.children.len - 1, 0):
    if n.children[i].tag == "stmts":
      result.bodyIdx = i
      break
  if result.bodyIdx < 0:
    return
  var head = n.children[1]
  result.category = categoryInPragmas(head)
  if head.tag == "pragmax" and head.children.len >= 1:
    head = head.children[0]
  var nameNode = head
  if head.tag == "infix" and head.children.len >= 3 and
      head.children[0].isIdent("->"):
    nameNode = head.children[1]
    if result.category.len == 0:
      result.category = categoryInPragmas(head.children[2])
  if nameNode.tag in ["call", "oconst"] and nameNode.children.len >= 1 and
      nameNode.children[0].tag == "ident":
    result.name = nameNode.children[0].atom
    result.headNameIdx = 1
  elif nameNode.tag == "ident":
    result.name = nameNode.atom
  if result.name.len == 0:
    return
  if result.category.len == 0:
    result.category = "custom"
  result.isWidget = true

proc classifyDoc*(doc: var Doc) =
  for t in doc.tops.mitems:
    let info = widgetHeadInfo(t.nif)
    if info.isWidget:
      t.isWidget = true
      t.widgetName = info.name
      t.category = info.category

proc isCallShaped*(n: NifNode): string =
  ## head ident of a call/cmd node, "" when not call-shaped
  if n.tag in ["call", "cmd"] and n.children.len >= 1 and
      n.children[0].tag == "ident":
    n.children[0].atom
  else:
    ""

proc isWidgetCallName*(name: string; knownWidgets: seq[string]): bool =
  if name.len == 0: return false
  if name in knownWidgets or name in layoutNames: return true
  name[0] in 'A' .. 'Z' ## ellipse convention: widgets are capitalized

proc classifyElems*(stmts: NifNode; knownWidgets: seq[string]): seq[UiElem]

proc classifyCall(n: NifNode; knownWidgets: seq[string]): UiElem =
  let name = isCallShaped(n)
  result = UiElem(kind: ueCall, nif: n, callName: name)
  # children source: trailing stmts block (minus event stmts) or [...] arg
  var srcIdx = -1
  for i, c in n.children:
    if i > 0 and c.tag == "bracket":
      srcIdx = i
      result.childFromBracket = true
      break
  if srcIdx < 0:
    for i in countdown(n.children.len - 1, 0):
      if i > 0 and n.children[i].tag == "stmts":
        srcIdx = i
        break
  if srcIdx >= 0:
    let src = n.children[srcIdx]
    if src.tag == "bracket":
      for item in src.children:
        let h = isCallShaped(item)
        if h.len > 0 and isWidgetCallName(h, knownWidgets):
          result.children.add classifyCall(item, knownWidgets)
        else:
          result.children.add UiElem(kind: ueRaw, nif: item)
    else:
      for item in src.children:
        if isCallShaped(item) == "event":
          continue ## events are not layout elems; see callEvents
        let h = isCallShaped(item)
        if h.len > 0 and isWidgetCallName(h, knownWidgets):
          result.children.add classifyCall(item, knownWidgets)
        else:
          result.children.add UiElem(kind: ueRaw, nif: item)

proc classifyOne*(n: NifNode; knownWidgets: seq[string]): UiElem =
  ## classify a single statement node as an element (call or raw)
  let wrapped = NifNode(tag: "stmts", children: @[n])
  classifyElems(wrapped, knownWidgets)[0]

proc classifyElems*(stmts: NifNode; knownWidgets: seq[string]): seq[UiElem] =
  if stmts.tag != "stmts":
    return @[UiElem(kind: ueRaw, nif: stmts)]
  for item in stmts.children:
    let h = isCallShaped(item)
    if h.len > 0 and isWidgetCallName(h, knownWidgets):
      result.add classifyCall(item, knownWidgets)
    else:
      result.add UiElem(kind: ueRaw, nif: item)

proc rebuildElemNif(e: UiElem): NifNode =
  result = e.nif
  if e.kind != ueCall:
    return
  let wantTag = if e.childFromBracket: "bracket" else: "stmts"
  for i, c in result.children:
    if i > 0 and c.tag == wantTag:
      var kept: seq[NifNode]
      if not e.childFromBracket:
        for s in c.children: ## preserve event stmts, they lead the block
          if isCallShaped(s) == "event":
            kept.add s
      for ch in e.children:
        kept.add rebuildElemNif(ch)
      if kept.len == 0 and not e.childFromBracket:
        if e.callName in ["Row", "Column", "row", "column"]:
          ## emptied layout containers keep their children slot as an
          ## empty bracket: Row([]) is valid, a bare "Row:" is not
          result.children[i].tag = "bracket"
        else:
          result.children[i].children = @[NifNode(tag: "discard")]
          break
      result.children[i].children = kept
      break

proc callEvents*(e: UiElem): seq[UiEvent] =
  ## `event Pressed: body` stmts in the call's trailing block
  if e.kind != ueCall:
    return
  for c in e.nif.children:
    if c.tag == "stmts":
      for s in c.children:
        if isCallShaped(s) == "event" and s.children.len >= 3:
          result.add UiEvent(name: s.children[1].atom, body: s.children[2])

proc widgetParams(headNameNode: NifNode): seq[UiParam] =
  if headNameNode.tag notin ["call", "oconst"]:
    return
  for p in headNameNode.children[1 .. ^1]:
    case p.tag
    of "kv":
      if p.children.len >= 2:
        result.add UiParam(name: p.children[0].atom,
          typeText: nifToNim(p.children[1]))
    of "vv":
      if p.children.len >= 2:
        result.add UiParam(name: p.children[0].atom, hasDefault: true,
          defaultText: nifToNim(p.children[1]))
    of "identdefs":
      if p.children.len >= 2:
        var par = UiParam(name: p.children[0].atom)
        if p.children.len >= 3 and p.children[1].tag != "empty":
          par.typeText = nifToNim(p.children[1])
        if p.children.len >= 3 and p.children[2].tag != "empty":
          par.hasDefault = true
          par.defaultText = nifToNim(p.children[2])
        result.add par
    of "ident":
      result.add UiParam(name: p.atom)
    else:
      discard

proc collectIdents(n: NifNode; acc: var seq[string]) =
  if n.tag == "ident":
    acc.add n.atom
  for c in n.children:
    collectIdents(c, acc)

proc buildWrapStmts*(n: NifNode): NifNode =
  ## if n is a currentUi().gui.build wrapper call, its inner stmts
  var empty: NifNode
  empty.tag = "empty"
  if n.tag notin ["call", "cmd"] or n.children.len < 2:
    return empty
  var atoms: seq[string]
  collectIdents(n.children[0], atoms)
  if "build" notin atoms or ("gui" notin atoms and "currentUi" notin atoms):
    return empty
  for i, c in n.children:
    if i > 0 and c.tag == "stmts":
      return c
  empty

proc widgetView*(doc: Doc; topIndex: int; knownWidgets: seq[string]): UiWidget =
  ## typed view over tops[topIndex]; raises when it is not a widget def
  let top = doc.tops[topIndex]
  let info = widgetHeadInfo(top.nif)
  doAssert info.isWidget, "top " & $topIndex & " is not a widget definition"
  result.topIndex = topIndex
  result.name = info.name
  result.category = info.category
  var head = top.nif.children[1]
  if head.tag == "pragmax" and head.children.len >= 1:
    head = head.children[0]
  var nameNode = head
  if head.tag == "infix" and head.children.len >= 3:
    nameNode = head.children[1]
  result.params = widgetParams(nameNode)
  let bodyStmts = top.nif.children[info.bodyIdx]
  result.body = classifyElems(bodyStmts, knownWidgets)
  result.wrapIndex = -1
  if bodyStmts.tag == "stmts":
    for wi, child in bodyStmts.children:
      let inner = buildWrapStmts(child)
      if inner.tag == "stmts":
        result.wrapNode = child
        result.wrapIndex = wi
        result.body = classifyElems(inner, knownWidgets)
        break

proc commitWidget*(doc: var Doc; w: UiWidget) =
  ## write a widget view back into the doc; marks the top dirty
  let info = widgetHeadInfo(doc.tops[w.topIndex].nif)
  doAssert info.isWidget
  var body = doc.tops[w.topIndex].nif.children[info.bodyIdx]
  var rebuilt: seq[NifNode]
  for e in w.body:
    rebuilt.add rebuildElemNif(e)
  if w.wrapNode.tag.len > 0:
    var wrap = w.wrapNode
    for i, c in wrap.children:
      if i > 0 and c.tag == "stmts":
        wrap.children[i].children = rebuilt
        break
    if w.wrapIndex >= 0 and w.wrapIndex < body.children.len:
      var newChildren: seq[NifNode]
      for i in 0 ..< w.wrapIndex:
        newChildren.add body.children[i]
      newChildren.add wrap
      for i in w.wrapIndex + 1 ..< body.children.len:
        newChildren.add body.children[i]
      body.children = newChildren
    else:
      body.children = @[wrap]
  else:
    body.children = rebuilt
  doc.tops[w.topIndex].nif.children[info.bodyIdx] = body
  doc.tops[w.topIndex].dirty = true

proc widgetTops*(doc: Doc): seq[int] =
  for i, t in doc.tops:
    if t.isWidget:
      result.add i

proc definedWidgetNames*(doc: Doc): seq[string] =
  for t in doc.tops:
    if t.isWidget:
      result.add t.widgetName