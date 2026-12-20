## Widget-definition decomposition + structural edits over the NIF
## tree of a top-level `widget` definition. Pure transforms on a
## candidate NifNode copy: views dispatch through model/editing.nim
## (commitDefCandidate / fragment field kinds), which validates by
## render+reparse before anything touches the doc.
##
## Legal param shapes round-trip through Nim source: `name: Type`
## (kv) and `name = default` (vv, type inferred). A typed param with
## a default cannot be written in a widget cmd head at all (Nim
## grammar), so such params -- and grouped bare-ident params -- make
## the view unrecognized and the editor falls back to raw source.

import std/[strutils]
import ellipse/uisnap/uisnap

const defFeatures* = ["Focusable", "Hot", "Interactive", "Container", "Region"]

type
  DefParamKind* = enum dpBare, dpTyped, dpDefault, dpOther

  DefParamView* = object
    name*: string
    kind*: DefParamKind
    typeText*: string
    defaultText*: string
    childIdx*: int ## index into nameNode children (0 = widget name)

  DefEmitsView* = object
    stmtIdx*: int ## into the displayed body statements
    name*: string
    fieldsText*: string
    fullText*: string

  DefHandlerView* = object
    stmtIdx*: int ## into the displayed body statements
    name*: string
    bodyText*: string

  WidgetDefView* = object
    ok*: bool
    reason*: string ## why the raw-source fallback applies, when not ok
    name*: string
    hasParens*: bool
    params*: seq[DefParamView]
    hasReturn*: bool
    returnText*: string
    features*: seq[string] ## declared subset of defFeatures, declared order
    category*: string ## declared category, "" when undeclared
    hasPragmas*: bool
    emits*: seq[DefEmitsView]
    handlers*: seq[DefHandlerView]
    bodyTexts*: seq[string] ## rendered text per displayed body statement

proc nodeAtVar(n: var NifNode; path: openArray[int]): var NifNode =
  var cur = addr n
  for i in path:
    cur = addr cur[].children[i]
  result = cur[]

proc nodeAt(n: NifNode; path: openArray[int]): NifNode =
  result = n
  for i in path:
    result = result.children[i]

proc renderStmt(n: NifNode): string =
  result = nifToNim(NifNode(tag: "stmts", children: @[n]))
  while result.len > 0 and result[^1] in {'\n', '\r'}:
    result.setLen(result.len - 1)
  while result.len > 0 and result[0] == '\n':
    result.delete(0 .. 0)

proc renderStmts(n: NifNode): string =
  ## statements node -> its rendered lines (no trailing newline)
  result = ""
  for i, c in n.children:
    if i > 0: result.add '\n'
    result.add renderStmt(c)

type HeadParts = object
  namePath: seq[int]
  returnPath: seq[int] ## [] when no `-> T`
  pragmasPath: seq[int] ## [] when no pragmas block
  infixPath: seq[int] ## [] when no `->`
  hasParens: bool

proc headParts(top: NifNode): HeadParts =
  ## locate name node / return type / pragmas inside the cmd head.
  ## shapes: infix(->, name, ret[pragmax?]) | pragmax(name, pragmas) |
  ## pragmax(infix(...), pragmas) | bare name node
  result.namePath = @[1]
  let head = top.children[1]
  var hp = @[1]
  var h = head
  if h.tag == "pragmax" and h.children.len >= 2 and
      h.children[0].tag == "infix" and h.children[1].tag == "pragmas":
    result.pragmasPath = hp & @[1]
    hp = hp & @[0]
    h = h.children[0]
  if h.tag == "infix" and h.children.len >= 3 and
      h.children[0].isIdent("->"):
    result.infixPath = hp
    result.namePath = hp & @[1]
    let ret = h.children[2]
    if ret.tag == "pragmax" and ret.children.len >= 2 and
        ret.children[1].tag == "pragmas":
      result.pragmasPath = hp & @[2, 1]
      result.returnPath = hp & @[2, 0]
    else:
      result.returnPath = hp & @[2]
  elif h.tag == "pragmax" and h.children.len >= 2 and
      h.children[1].tag == "pragmas":
    result.pragmasPath = hp & @[1]
    result.namePath = hp & @[0]
  let nameNode = top.nodeAt(result.namePath)
  result.hasParens = nameNode.tag in ["call", "oconst"]

proc bodyStmtsPath(top: NifNode): seq[int] =
  ## path to the displayed body stmts (inside a gui.build wrap when
  ## the widget body is wrapped; see widgetView in doc.nim)
  let info = widgetHeadInfo(top)
  result = @[info.bodyIdx]
  let stmts = top.children[info.bodyIdx]
  if stmts.tag != "stmts": return
  for wi, child in stmts.children:
    if buildWrapStmts(child).tag == "stmts":
      for j, c in child.children:
        if c.tag == "stmts":
          return result & @[wi, j]

proc pragmaEntries(top: NifNode; parts: HeadParts): seq[NifNode] =
  if parts.pragmasPath.len == 0: return @[]
  top.nodeAt(parts.pragmasPath).children

proc categoryOfEntries(entries: seq[NifNode]): string =
  for e in entries:
    if e.tag in ["vv", "kv"] and e.children.len >= 2 and
        e.children[0].isIdent("category") and
        e.children[1].tag == "strlit":
      return e.children[1].atom
    if e.tag == "call" and e.children.len >= 2 and
        e.children[0].isIdent("category") and
        e.children[1].tag == "strlit":
      return e.children[1].atom
  ""

proc isCategoryEntry(e: NifNode): bool =
  (e.tag in ["vv", "kv"] and e.children.len >= 1 and
    e.children[0].isIdent("category")) or
  (e.tag == "call" and e.children.len >= 1 and
    e.children[0].isIdent("category"))

proc emitsFieldsText(stmt: NifNode): tuple[name, fields: string] =
  ## `emits Name(a: T, b = d)` statement -> name + rendered field list
  if stmt.children.len < 2: return
  let head = stmt.children[1]
  if head.tag == "ident":
    return (head.atom, "")
  if head.tag in ["call", "oconst"] and head.children.len >= 1:
    result.name = head.children[0].atom
    var parts: seq[string]
    for c in head.children[1 .. ^1]:
      parts.add nifToNim(c).strip()
    result.fields = parts.join(", ")

proc handlerOf(stmt: NifNode; stmtIdx: int): seq[DefHandlerView] =
  ## handlers declared by one body statement: a bare `event Name:`
  ## or the event sections of a `handleEvents:` block
  if isCallShaped(stmt) == "event" and stmt.children.len >= 3:
    result.add DefHandlerView(stmtIdx: stmtIdx, name: stmt.children[1].atom,
      bodyText: renderStmts(stmt.children[2]))
  elif isCallShaped(stmt) == "handleEvents" and stmt.children.len >= 2:
    let inner = stmt.children[1]
    if inner.tag == "stmts":
      for s in inner.children:
        if isCallShaped(s) == "event" and s.children.len >= 3:
          result.add DefHandlerView(stmtIdx: stmtIdx,
            name: s.children[1].atom, bodyText: renderStmts(s.children[2]))

proc widgetDefView*(top: NifNode): WidgetDefView =
  ## decompose a widget definition top for the code-form editor;
  ## ok=false (with reason) means: show the raw source fallback
  let info = widgetHeadInfo(top)
  if not info.isWidget:
    return WidgetDefView(ok: false, reason: "not a widget definition")
  result.name = info.name
  let parts = headParts(top)
  result.hasParens = parts.hasParens
  if parts.returnPath.len > 0:
    result.hasReturn = true
    result.returnText = renderStmt(top.nodeAt(parts.returnPath))
  let entries = pragmaEntries(top, parts)
  result.hasPragmas = parts.pragmasPath.len > 0
  result.category = categoryOfEntries(entries)
  for e in entries:
    if e.tag == "ident" and e.atom in defFeatures:
      result.features.add e.atom
  ## params
  result.ok = true
  if parts.hasParens:
    let nameNode = top.nodeAt(parts.namePath)
    for ci in 1 ..< nameNode.children.len:
      let c = nameNode.children[ci]
      var p = DefParamView(childIdx: ci)
      case c.tag
      of "ident":
        p.name = c.atom; p.kind = dpBare
      of "kv":
        if c.children.len >= 2 and c.children[0].tag == "ident":
          p.name = c.children[0].atom; p.kind = dpTyped
          p.typeText = renderStmt(c.children[1])
      of "vv":
        if c.children.len >= 2 and c.children[0].tag == "ident":
          p.name = c.children[0].atom; p.kind = dpDefault
          p.defaultText = renderStmt(c.children[1])
      else:
        p.kind = dpOther
      result.params.add p
      if p.kind == dpBare:
        result.ok = false
        result.reason = "grouped or untyped parameter `" & p.name &
          "` -- edit in raw source"
      elif p.kind == dpOther:
        result.ok = false
        result.reason = "unsupported parameter shape for `" & p.name &
          "` -- edit in raw source"
  ## body
  let stmts = top.nodeAt(bodyStmtsPath(top))
  if stmts.tag == "stmts":
    for i, s in stmts.children:
      result.bodyTexts.add renderStmt(s)
      if isCallShaped(s) == "emits":
        let (nm, fields) = emitsFieldsText(s)
        result.emits.add DefEmitsView(stmtIdx: i, name: nm,
          fieldsText: fields, fullText: result.bodyTexts[^1])
      for h in handlerOf(s, i):
        result.handlers.add h

# --- candidate transforms (mutate a copy; "" return = ok) ----------------

proc parseExprNode(text: string): tuple[node: NifNode, err: string] =
  let (root, errors) = nimToNif("discard " & text.strip() & "\n", "snippet.nim")
  if errors.len > 0 or root.children.len == 0:
    return (NifNode(), errors.join("; "))
  var node = root.children[0]
  if node.tag == "discard" and node.children.len >= 1 and
      node.children[0].tag != "empty":
    node = node.children[0]
  (node, "")

proc parseStmtNode(text: string): tuple[node: NifNode, err: string] =
  let (root, errors) = nimToNif(text.strip() & "\n", "snippet.nim")
  if errors.len > 0 or root.children.len == 0:
    return (NifNode(), errors.join("; "))
  (root.children[0], "")

proc paramNodeAt(top: var NifNode; parts: HeadParts;
                 viewIdx: int): var NifNode =
  let nameNode = addr top.nodeAtVar(parts.namePath)
  result = nameNode[].children[viewIdx + 1]

proc setDefParamName*(top: var NifNode; idx: int; newName: string): string =
  let (node, err) = parseExprNode(newName)
  if err.len > 0 or node.tag != "ident" or node.atom != newName.strip():
    return "invalid parameter name `" & newName & "`"
  let parts = headParts(top)
  let p = addr paramNodeAt(top, parts, idx)
  if p[].tag == "ident":
    p[].atom = node.atom
  elif p[].children.len >= 1:
    p[].children[0].atom = node.atom
  else:
    return "unsupported parameter shape"
  ""

proc setDefParamType*(top: var NifNode; idx: int; text: string): string =
  let parts = headParts(top)
  let p = addr paramNodeAt(top, parts, idx)
  if p[].tag != "kv":
    return "parameter has no declared type (its type is inferred from " &
      "the default); change the default or edit raw source"
  let (node, err) = parseExprNode(text)
  if err.len > 0: return "invalid type `" & text & "`: " & err
  p[].children[1] = node
  ""

proc setDefParamDefault*(top: var NifNode; idx: int; text: string): string =
  let parts = headParts(top)
  let p = addr paramNodeAt(top, parts, idx)
  if p[].tag != "vv":
    return "parameter has no default; add one in raw source " &
      "(typed params cannot carry defaults in a widget head)"
  if text.strip().len == 0:
    return "default cannot be empty"
  let (node, err) = parseExprNode(text)
  if err.len > 0: return "invalid default `" & text & "`: " & err
  p[].children[1] = node
  ""

proc addDefParam*(top: var NifNode; name: string; typeText: string): string =
  ## append `name: typeText` (kv), creating the parens when the head
  ## is a bare name
  let (nameNode, nameErr) = parseExprNode(name)
  if nameErr.len > 0 or nameNode.tag != "ident":
    return "invalid parameter name `" & name & "`"
  let (typeNode, typeErr) = parseExprNode(typeText)
  if typeErr.len > 0:
    return "invalid type `" & typeText & "`: " & typeErr
  let parts = headParts(top)
  if not parts.hasParens:
    let bare = top.nodeAtVar(parts.namePath)
    top.nodeAtVar(parts.namePath) =
      treeNode("call", bare)
  let nn = addr top.nodeAtVar(parts.namePath)
  nn[].children.add treeNode("kv", identNode(name.strip()), typeNode)
  ""

proc removeDefParam*(top: var NifNode; idx: int): string =
  let parts = headParts(top)
  let nn = addr top.nodeAtVar(parts.namePath)
  let ci = idx + 1
  if ci < 1 or ci >= nn[].children.len:
    return "parameter index out of range"
  nn[].children.delete(ci)
  ""

proc setDefReturn*(top: var NifNode; text: string): string =
  var typeNode: NifNode
  if text.strip().len > 0:
    let (node, err) = parseExprNode(text)
    if err.len > 0: return "invalid return type `" & text & "`: " & err
    typeNode = node
  let parts = headParts(top)
  if parts.infixPath.len == 0:
    if text.strip().len == 0: return ""
    ## no return yet: wrap the name node in infix ->
    let nameNode = top.nodeAt(parts.namePath)
    top.nodeAtVar(parts.namePath) =
      treeNode("infix", identNode("->"), nameNode, typeNode)
    return ""
  if text.strip().len == 0:
    ## drop the return; keep pragmas by moving them onto the name node
    let nameNode = top.nodeAt(parts.namePath)
    let infix = top.nodeAt(parts.infixPath)
    var replacement = nameNode
    if parts.pragmasPath.len > 2 and
        parts.pragmasPath[0 .. ^3] == parts.infixPath and
        parts.pragmasPath[^2] == 2:
      ## pragmas wrapped the return type: rewrap the name node
      let pragmas = top.nodeAt(parts.pragmasPath)
      replacement = treeNode("pragmax", nameNode, pragmas)
    top.nodeAtVar(parts.infixPath) = replacement
    discard infix
    return ""
  top.nodeAtVar(parts.returnPath) = typeNode
  ""

proc setDefFeatures*(top: var NifNode; features: seq[string];
                     category: string): string =
  ## rebuild the pragmas block: category entry, feature idents,
  ## then any pre-existing unknown entries (preserved verbatim)
  let parts = headParts(top)
  var preserved: seq[NifNode]
  for e in pragmaEntries(top, parts):
    if e.tag == "ident" and e.atom in defFeatures: continue
    if isCategoryEntry(e): continue
    preserved.add e
  var entries: seq[NifNode]
  if category.strip().len > 0:
    entries.add treeNode("vv", identNode("category"),
      strLitNode(category.strip()))
  for f in features:
    if f in defFeatures:
      entries.add identNode(f)
  entries.add preserved
  if entries.len == 0:
    if parts.pragmasPath.len == 0: return ""
    ## unwrap: replace the pragmax holding these pragmas by its head
    let pragmasParent = parts.pragmasPath[0 .. ^2]
    let holder = top.nodeAt(pragmasParent)
    if holder.tag == "pragmax" and holder.children.len >= 1:
      top.nodeAtVar(pragmasParent) = holder.children[0]
    return ""
  let pragmasNode = treeNode("pragmas", entries)
  if parts.pragmasPath.len > 0:
    top.nodeAtVar(parts.pragmasPath) = pragmasNode
    return ""
  ## no pragmas yet: wrap the return type when there is one,
  ## else the name node
  if parts.returnPath.len > 0:
    let ret = top.nodeAt(parts.returnPath)
    top.nodeAtVar(parts.returnPath) = treeNode("pragmax", ret, pragmasNode)
  else:
    let nameNode = top.nodeAt(parts.namePath)
    top.nodeAtVar(parts.namePath) = treeNode("pragmax", nameNode, pragmasNode)
  ""

proc displayStmtsVar(top: var NifNode): var NifNode =
  let path = bodyStmtsPath(top)
  result = top.nodeAtVar(path)

proc insertDefEmits*(top: var NifNode; pos: int; name: string;
                     fields: string): string =
  var src = "emits " & name.strip()
  if fields.strip().len > 0:
    src.add "(" & fields.strip() & ")"
  let (node, err) = parseStmtNode(src)
  if err.len > 0: return "invalid emits `" & src & "`: " & err
  if isCallShaped(node) != "emits":
    return "invalid emits `" & src & "`"
  let stmts = addr displayStmtsVar(top)
  stmts[].children.insert(node, clamp(pos, 0, stmts[].children.len))
  ""

proc setDefEmitsText*(top: var NifNode; stmtIdx: int; text: string): string =
  let (node, err) = parseStmtNode(text)
  if err.len > 0: return "invalid emits `" & text & "`: " & err
  if isCallShaped(node) != "emits":
    return "expected an `emits Name(fields)` statement"
  let stmts = addr displayStmtsVar(top)
  if stmtIdx < 0 or stmtIdx >= stmts[].children.len:
    return "emits statement not found"
  stmts[].children[stmtIdx] = node
  ""

proc parseBodyStmts(text: string): tuple[node: NifNode, err: string] =
  let (root, errors) = nimToNif(text.strip() & "\n", "snippet.nim")
  if errors.len > 0:
    return (NifNode(), errors.join("; "))
  (root, "")

proc insertDefHandler*(top: var NifNode; pos: int; name: string;
                       bodyText: string): string =
  if name.strip().len == 0: return "handler needs an event name"
  let body = if bodyText.strip().len > 0: bodyText.strip() else: "discard"
  var src = "handleEvents:\n  event " & name.strip() & ":"
  for line in body.splitLines:
    src.add "\n    " & line
  let (stmt, err) = parseStmtNode(src)
  if err.len > 0: return "invalid handler body: " & err
  if isCallShaped(stmt) != "handleEvents":
    return "invalid handler for " & name.strip()
  let stmts = addr displayStmtsVar(top)
  stmts[].children.insert(stmt, clamp(pos, 0, stmts[].children.len))
  ""

proc setDefHandlerBody*(top: var NifNode; handlerName: string;
                        bodyText: string): string =
  let (bodyStmts, err) = parseBodyStmts(
    if bodyText.strip().len > 0: bodyText else: "discard")
  if err.len > 0: return "invalid handler body: " & err
  for si, s in top.nodeAt(bodyStmtsPath(top)).children:
    if isCallShaped(s) == "event" and s.children.len >= 3 and
        s.children[1].atom == handlerName:
      displayStmtsVar(top).children[si].children[2] = bodyStmts
      return ""
    if isCallShaped(s) == "handleEvents" and s.children.len >= 2 and
        s.children[1].tag == "stmts":
      for j, ev in s.children[1].children:
        if isCallShaped(ev) == "event" and ev.children.len >= 3 and
            ev.children[1].atom == handlerName:
          displayStmtsVar(top).children[si].children[1].children[j]
            .children[2] = bodyStmts
          return ""
  "handler `" & handlerName & "` not found"

proc insertDefStmt*(top: var NifNode; pos: int; text: string): string =
  let (root, err) = parseBodyStmts(text)
  if err.len > 0: return "invalid statement: " & err
  if root.children.len == 0: return "empty statement"
  let stmts = addr displayStmtsVar(top)
  var at = clamp(pos, 0, stmts[].children.len)
  for node in root.children:
    stmts[].children.insert(node, at)
    inc at
  ""

proc removeDefBodyStmt*(top: var NifNode; stmtIdx: int): string =
  let stmts = addr displayStmtsVar(top)
  if stmtIdx < 0 or stmtIdx >= stmts[].children.len:
    return "statement not found"
  stmts[].children.delete(stmtIdx)
  ""

proc makeWidgetDef*(name: string): tuple[node: NifNode, err: string] =
  ## skeleton definition for a brand-new widget, parsed so the node
  ## carries real line info and renders as ordinary source
  let src = "widget " & name.strip() &
    "(title: string) -> WidgetNode {.Region.}:\n  discard\n"
  let (root, errors) = nimToNif(src, "new-widget.nim")
  if errors.len > 0 or root.children.len != 1:
    return (NifNode(), "invalid widget name '" & name.strip() & "'")
  let info = widgetHeadInfo(root.children[0])
  if not info.isWidget or info.name != name.strip():
    return (NifNode(), "invalid widget name '" & name.strip() & "'")
  (root.children[0], "")

proc validateDefCandidate*(top: NifNode; expectedName: string): string =
  ## render + reparse: the candidate must survive as Nim source and
  ## still define the same widget
  let text = nifToNim(NifNode(tag: "stmts", children: @[top]))
  let (root, errors) = nimToNif(text, "candidate.nim")
  if errors.len > 0:
    return "candidate rejected: " & errors.join("; ")
  if root.children.len != 1:
    return "candidate rejected: expected one widget definition"
  let info = widgetHeadInfo(root.children[0])
  if not info.isWidget or info.name != expectedName:
    return "candidate rejected: must define widget " & expectedName
  ""