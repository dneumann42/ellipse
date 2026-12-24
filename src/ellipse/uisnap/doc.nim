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
    emptySource*: string ## whitespace in files without a syntax tree

  UiElem* = object
    nif*: NifNode ## authoritative subtree; children below are views
    case
    of Call:
      callName*: string
      children*: seq[UiElem] ## classified nested elems (bracket or trailing block)
      childFromBracket*: bool ## children came from a [...] arg, not trailing stmts
    of Raw:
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
    ## full-head fields, filled by widgetFormView only
    features*: seq[string] ## canonical pragma features, declared order
    returnType*: string ## text after ->, "" when the widget has none
    emits*: seq[UiEmitDecl] ## body-level emits declarations
    handlers*: seq[UiHandlerDecl] ## body-level event handlers
    bodyText*: string ## body statements minus emits/event lines
    aboveText*: string ## rendered tops before this widget in its file
    belowText*: string ## rendered tops after this widget in its file

  UiEmitDecl* = object
    name*: string
    fieldsText*: string ## field: T, ... inside parens; "" = reference

  UiHandlerDecl* = object
    name*: string
    binding*: string ## payload name; "" for a bare event head
    bodyText*: string ## handler statements, rendered

  UiEvent* = object
    name*: string
    body*: NifNode ## the event handler stmts node

const LayoutNames* = ["row", "column", "box", "grid", "stack", "island",
                      "spacer", "layer"]


func callNameOf*(e: UiElem): string =
  case e:
  of Call(name, _, _): result = name
  else: discard

proc isCall*(e: UiElem): bool =
  case e:
  of Call: true
  else: false

proc parseDoc*(src: string; filename = "input.nim"):
    tuple[doc: Doc, errors: seq[string]] =
  let (root, errors) = nimToNif(src, filename)
  result.errors = errors
  var offsets = @[0]
  for i, ch in src:
    if ch == '\n':
      offsets.add i + 1
  let tops = if root.tag == "stmts": root.children else: @[root]
  if tops.len == 0:
    result.doc.emptySource = src
    return
  var start = 0
  for i, t in tops:
    var finish = src.len
    if i + 1 < tops.len:
      let next = tops[i + 1]
      if next.line in 1 .. offsets.len:
        finish = offsets[next.line - 1]
        if next.line == t.line:
          finish += max(0, next.col)
        elif next.tag in ["typesection", "letsection", "varsection", "constsection"]:
          # Section positions may start on the first declaration.
          var line = next.line - 2
          while line >= 0:
            let previous = src[offsets[line] ..< offsets[line + 1]].strip()
            if previous.len > 0 and not previous.startsWith("#"):
              if previous in ["type", "let", "var", "const"]:
                finish = offsets[line]
              break
            dec line
    finish = clamp(finish, start, src.len)
    result.doc.tops.add TopNode(nif: t, srcText: src[start ..< finish])
    start = finish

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
  if name in knownWidgets or name in LayoutNames: return true
  name[0] in 'A' .. 'Z' ## ellipse convention: widgets are capitalized

proc classifyElems*(stmts: NifNode; knownWidgets: seq[string]): seq[UiElem]

proc classifyCall(n: NifNode; knownWidgets: seq[string]): UiElem =
  let name = isCallShaped(n)
  result = Call(nif: n, callName: name)
  case result:
  of Call(callName, children, childFromBracket):
    # children source: trailing stmts block (minus event stmts) or [...] arg
    var srcIdx = -1
    for i, c in n.children:
      if i > 0 and c.tag == "bracket":
        srcIdx = i
        childFromBracket = true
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
            children.add classifyCall(item, knownWidgets)
          else:
            children.add Raw(nif: item)
      else:
        for item in src.children:
          if isCallShaped(item) == "event":
            continue ## events are not layout elems; see callEvents
          let h = isCallShaped(item)
          if h.len > 0 and isWidgetCallName(h, knownWidgets):
            children.add classifyCall(item, knownWidgets)
          else:
            children.add Raw(nif: item)
  else:
    discard

proc classifyOne*(n: NifNode; knownWidgets: seq[string]): UiElem =
  ## classify a single statement node as an element (call or raw)
  let wrapped = NifNode(tag: "stmts", children: @[n])
  classifyElems(wrapped, knownWidgets)[0]

proc classifyElems*(stmts: NifNode; knownWidgets: seq[string]): seq[UiElem] =
  if stmts.tag != "stmts":
    return @[Raw(nif: stmts)]
  for item in stmts.children:
    let h = isCallShaped(item)
    if h.len > 0 and isWidgetCallName(h, knownWidgets):
      result.add classifyCall(item, knownWidgets)
    else:
      result.add Raw(nif: item)

const RowColumnNames* = ["Row", "Column"]

const BlockExprTags* = ["call", "dot", "infix", "prefix", "par",
  "oconst", "tup", "bracket", "at", "ident", "strlit", "rstrlit",
  "tristrlit", "intlit", "floatlit", "charlit", "uintlit", "empty",
  "nil", "cast", "conv", "addr", "deref", "checkeddot", "postfix",
  "vv", "kv", "hiddencc", "callstrlit", "curly", "curlyat", "staticexpr"]

proc blockChildOk(e: UiElem): bool =
  ## every child can stand as one line of a trailing block: a widget
  ## call, or a raw expression (never a control-flow statement)
  case e:
  of Call(_, children, _):
    for ch in children:
      if ch.isCall:
        continue
      if ch.nif.tag in BlockExprTags:
        continue
      return false
    true
  else:
    true

proc rebuildElemNif(e: UiElem): NifNode =
  result = e.nif
  case e:
  of Call(callName, children, childFromBracket):
    let isRowColumn = callName in RowColumnNames
    ## Row/Column always generate in block form: a [...] children arg
    ## becomes the trailing stmts block (moved last, after named args).
    ## An empty block drops the stmts node entirely, so a childless
    ## Row renders as a plain call instead of a dangling colon.
    let convert = isRowColumn and childFromBracket and blockChildOk(e)
    if convert:
      var kept: seq[NifNode]
      for ch in children:
        kept.add rebuildElemNif(ch)
      var pruned: seq[NifNode]
      for c in result.children:
        if c.tag != "bracket":
          pruned.add c
      if kept.len > 0:
        pruned.add NifNode(tag: "stmts", children: kept)
      result.children = pruned
      return
    let wantTag = if childFromBracket: "bracket" else: "stmts"
    var found = false
    for i, c in result.children:
      if i > 0 and c.tag == wantTag:
        found = true
        var kept: seq[NifNode]
        if not childFromBracket:
          for s in c.children: ## preserve event stmts, they lead the block
            if isCallShaped(s) == "event":
              kept.add s
        for ch in children:
          kept.add rebuildElemNif(ch)
        if kept.len == 0 and not childFromBracket:
          if callName in ["Row", "Column", "row", "column"]:
            ## emptied layout containers keep their children slot as an
            ## empty bracket: Row([]) is valid, a bare "Row:" is not
            result.children[i].tag = "bracket"
          else:
            result.children[i].children = @[NifNode(tag: "discard")]
            break
        result.children[i].children = kept
        break
    if not found and not childFromBracket and children.len > 0:
      ## no stmts node yet (freshly built call): append the block
      var kept: seq[NifNode]
      for ch in children:
        kept.add rebuildElemNif(ch)
      if kept.len > 0:
        result.children.add NifNode(tag: "stmts", children: kept)
  else:
    discard

proc callEvents*(e: UiElem): seq[UiEvent] =
  ## `event Pressed: body` stmts in the call's trailing block
  if not e.isCall:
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
const WidgetFeatureNames* = ["Focusable", "Hot", "Interactive",
  "Container", "Region"]

proc pragmaEntriesOf(node: NifNode): seq[NifNode] =
  if node.tag == "pragmax" and node.children.len >= 2 and
      node.children[1].tag == "pragmas":
    result = node.children[1].children

proc widgetHeadFull*(n: NifNode):
    tuple[isWidget: bool, name, category, returnType: string,
          features: seq[string], bodyIdx, headNameIdx: int] =
  ## widgetHeadInfo plus the declared return type and pragma features
  ## (features may sit on the head or on the return type)
  let info = widgetHeadInfo(n)
  result.isWidget = info.isWidget
  result.name = info.name
  result.category = info.category
  result.bodyIdx = info.bodyIdx
  result.headNameIdx = info.headNameIdx
  if not info.isWidget:
    return
  var entries: seq[NifNode]
  entries.add pragmaEntriesOf(n.children[1])
  var head = n.children[1]
  if head.tag == "pragmax" and head.children.len >= 1:
    head = head.children[0]
  if head.tag == "infix" and head.children.len >= 3 and
      head.children[0].isIdent("->"):
    entries.add pragmaEntriesOf(head.children[2])
    var ret = head.children[2]
    if ret.tag == "pragmax" and ret.children.len >= 1:
      ret = ret.children[0]
    result.returnType = nifToNim(ret)
  for e in entries:
    if e.tag == "ident":
      for f in WidgetFeatureNames:
        if e.atom.toLowerAscii == f.toLowerAscii and
            f notin result.features:
          result.features.add f
          break

proc topsText*(doc: Doc; lo, hi: int): string =
  ## rendered text of tops[lo..<hi] (empty range gives "")
  for i in lo ..< hi:
    let t = doc.tops[i]
    if t.dirty:
      let wrapped = NifNode(tag: "stmts", children: @[t.nif])
      result.add nifToNim(wrapped).strip(leading = true, trailing = false)
      if result.len == 0 or result[^1] != '\n':
        result.add '\n'
    else:
      result.add t.srcText

proc stmtsTextOf(n: NifNode): string =
  var parts: seq[string]
  for c in n.children:
    parts.add nifToNim(c).strip()
  parts.join("\n")

proc widgetFormView*(doc: Doc; topIndex: int;
                    knownWidgets: seq[string]): UiWidget =
  ## widgetView plus everything the widget form edits: features,
  ## return type, emits/handler declarations, the remaining body as
  ## text, and the file content above/below this definition
  result = widgetView(doc, topIndex, knownWidgets)
  let top = doc.tops[topIndex]
  let full = widgetHeadFull(top.nif)
  result.features = full.features
  result.returnType = full.returnType
  result.aboveText = doc.topsText(0, topIndex)
  result.belowText = doc.topsText(topIndex + 1, doc.tops.len)
  let bodyStmts = top.nif.children[full.bodyIdx]
  if bodyStmts.tag == "stmts":
    var rest: seq[NifNode]
    for stmt in bodyStmts.children:
      let head = headIdent(stmt)
      if stmt.tag == "cmd" and head == "emits" and stmt.children.len >= 2:
        let d = stmt.children[1]
        var decl = UiEmitDecl()
        if d.tag == "ident":
          decl.name = d.atom
        elif d.tag in ["oconst", "call"] and d.children.len >= 1:
          decl.name = d.children[0].atom
          var fields: seq[string]
          for f in d.children[1 .. ^1]:
            fields.add nifToNim(f).strip()
          decl.fieldsText = fields.join(", ")
        if decl.name.len > 0:
          result.emits.add decl
      elif stmt.tag == "cmd" and head == "event" and
          stmt.children.len >= 3:
        var h = UiHandlerDecl()
        let eh = stmt.children[1]
        if eh.tag == "ident":
          h.name = eh.atom
        elif eh.tag == "call" and eh.children.len >= 1:
          h.name = eh.children[0].atom
          if eh.children.len >= 2 and eh.children[1].tag == "ident":
            h.binding = eh.children[1].atom
        h.bodyText = stmtsTextOf(stmt.children[2])
        if h.name.len > 0:
          result.handlers.add h
      else:
        rest.add stmt
    result.bodyText = stmtsTextOf(NifNode(tag: "stmts", children: rest))

