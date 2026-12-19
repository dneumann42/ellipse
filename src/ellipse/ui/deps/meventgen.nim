## shared event codegen: widget macro (mwidget) + handleEvents/defineEvent
## (mevents). plain NimNode macros here; nimony version was template plugins
## on NIF trees.
##
##   emits Toggled(on: bool)  # declares: generate type+kind+emit (ahead of proc)
##   emits Saved              # ref only, type already declared elsewhere
##   event Toggled(e): ...    # handler, top level of body only
##
## per declared event: object Toggled*, ToggledKind = fnv1a("module.Toggled")
## (+ registration), emit*(ev) dispatching on it. handler payload is `var`
## so e.field = x writes through to what reemit forwards; bare `reemit`
## becomes reemit(); return in a handler exits just that handler.
##
## frame (widget body / handleEvents block): pushEventFrame, rest in
## try/finally popEventFrame. "" id = unkeyed frame. generated names/params
## are hygienic (genSym); event types resolve in the DSL-using module.
## parser shapes (verified): emits -> Command(emits, ObjConstr|Call|Ident),
## event -> Command(event, head, StmtList).
{.push gcsafe.}


import std/macros

proc fnv1a*(s: string): uint32 =
  result = 2166136261'u32
  for ch in s:
    result = (result xor uint32(ord(ch))) * 16777619'u32

proc moduleNameOf*(info: LineInfo): string =
  let path = info.filename
  var start = 0
  var stop = path.len
  for i in 0 ..< path.len:
    if path[i] == '/' or path[i] == '\\':
      start = i + 1
  for i in start ..< path.len:
    if path[i] == '.':
      stop = i
      break
  result = ""
  for i in start ..< stop:
    result.add path[i]

template identNode(s: string): NimNode = newIdentNode(s)

proc exported(name: string): NimNode =
  newTree(nnkPostfix, newIdentNode("*"), newIdentNode(name))

proc pragmaList(n: varargs[NimNode]): NimNode =
  result = newNimNode(nnkPragma)
  for x in n:
    result.add x

proc addrOf(n: NimNode): NimNode =
  newTree(nnkCommand, newIdentNode("addr"), n)

proc routine(kind: NimNodeKind, name: NimNode, params, pragmas, body: NimNode): NimNode =
  newTree(kind, name, newEmptyNode(), newEmptyNode(), params, pragmas,
    newEmptyNode(), body)

type
  EventField* = object
    name*: string
    typ*: NimNode

  EventDecl* = object
    name*: string
    declares*: bool  ## true for `emits Name(...)`: generate the type
    fields*: seq[EventField]
    node*: NimNode  ## for error reports

  EventHandlerDecl* = object
    name*: string
    binding*: string  ## payload name; "" for `event Name:`
    body*: NimNode
    node*: NimNode

  EventSections* = object
    decls*: seq[EventDecl]
    handlers*: seq[EventHandlerDecl]
    rest*: seq[NimNode]  ## non-event stmts, in order
    error*: string
    errorAt*: NimNode

proc isCommandNamed(n: NimNode; name: string): bool =
  n.kind == nnkCommand and n[0].kind == nnkIdent and n[0].strVal == name

proc fail(s: var EventSections; msg: string; at: NimNode) =
  if s.error.len == 0:
    s.error = msg
    s.errorAt = at

proc parseEventHead*(s: var EventSections; owner: string; head: NimNode) =
  var d = EventDecl(name: "", declares: false, fields: @[], node: head)
  case head.kind
  of nnkIdent:
    d.name = head.strVal
  of nnkCall:
    if head.len < 1 or head[0].kind != nnkIdent:
      s.fail(owner & ": expected `Name` or `Name(field: T, ...)`", head)
      return
    d.name = head[0].strVal
    d.declares = true
    if head.len > 1:
      s.fail(owner & ": expected `Name` or `Name(field: T, ...)`", head)
      return
  of nnkObjConstr:
    if head.len < 1 or head[0].kind != nnkIdent:
      s.fail(owner & ": expected `Name` or `Name(field: T, ...)`", head)
      return
    d.name = head[0].strVal
    d.declares = true
    for i in 1 ..< head.len:
      let f = head[i]
      if f.kind != nnkExprColonExpr or f[0].kind != nnkIdent:
        s.fail(owner & ": event `" & d.name & "` fields need types: " &
          "`emits " & d.name & "(field: T)`", f)
        return
      d.fields.add EventField(name: f[0].strVal, typ: f[1])
  else:
    s.fail(owner & ": expected `Name` or `Name(field: T, ...)`", head)
    return
  for e in s.decls:
    if e.name == d.name:
      s.fail(owner & ": `emits " & d.name & "` appears twice", head)
      return
  s.decls.add d

proc parseHandler(s: var EventSections; owner: string; n: NimNode) =
  var h = EventHandlerDecl(name: "", binding: "", body: nil, node: n)
  let head = n[1]
  case head.kind
  of nnkIdent:
    h.name = head.strVal
  of nnkCall:
    if head.len < 1 or head[0].kind != nnkIdent:
      s.fail(owner & ": expected `event Name(e):` or `event Name:`", n)
      return
    h.name = head[0].strVal
    if head.len == 2 and head[1].kind == nnkIdent:
      h.binding = head[1].strVal
    elif head.len > 1:
      s.fail(owner & ": expected `event " & h.name &
        "(e):` -- one payload name", n)
      return
  else:
    s.fail(owner & ": expected `event Name(e):` or `event Name:`", n)
    return
  if n.len >= 3 and n[2].kind == nnkStmtList:
    h.body = n[2]
  else:
    s.fail(owner & ": `event " & h.name & "` needs a handler body", n)
    return
  for e in s.handlers:
    if e.name == h.name:
      s.fail(owner & ": two `event " & h.name & "` handlers", n)
      return
  s.handlers.add h

proc collectEventSections*(body: NimNode; owner: string;
                           allowEmits: bool): EventSections =
  result = EventSections(decls: @[], handlers: @[], rest: @[], error: "")
  for stmt in body:
    if isCommandNamed(stmt, "emits"):
      if stmt.len != 2:
        result.fail(owner & ": expected `Name` or `Name(field: T, ...)`",
          stmt)
      else:
        result.parseEventHead(owner, stmt[1])
    elif isCommandNamed(stmt, "event"):
      result.parseHandler(owner, stmt)
    else:
      result.rest.add stmt

proc findStrayEvent(n: NimNode; found: var NimNode): bool =
  if n.kind in {nnkCall, nnkCommand} and n.len > 0 and n[0].eqIdent("handleEvents"):
    return false
  if isCommandNamed(n, "event") and n.len >= 3 and n[2].kind == nnkStmtList:
    found = n
    return true
  if n.kind in {nnkCall, nnkCommand}:
    for c in n:
      if c.kind != nnkStmtList and findStrayEvent(c, found):
        return true
    return false
  for c in n:
    if findStrayEvent(c, found):
      return true
  return false

proc emittedName(n: NimNode): string =
  result = ""
  if n.kind in {nnkCall, nnkCommand} and n.len == 2 and n[0].eqIdent("emit"):
    case n[1].kind
    of nnkCall, nnkObjConstr:
      if n[1][0].kind == nnkIdent:
        result = n[1][0].strVal
    else:
      discard

proc findUndeclaredEmit(n: NimNode; decls: seq[EventDecl];
                        found: var NimNode; name: var string): bool =
  let e = emittedName(n)
  if e.len > 0:
    var known = false
    for d in decls:
      if d.name == e:
        known = true
    if not known:
      found = n
      name = e
      return true
  if n.kind in {nnkCall, nnkCommand}:
    for c in n:
      if c.kind != nnkStmtList and findUndeclaredEmit(c, decls, found, name):
        return true
    return false
  for c in n:
    if findUndeclaredEmit(c, decls, found, name):
      return true
  return false

proc checkSections*(s: var EventSections; owner: string; checkEmits: bool) =
  var found: NimNode = nil
  for r in s.rest:
    if findStrayEvent(r, found):
      s.fail(owner & ": `event` handlers must sit at the top level of the body",
        found)
      return
  if not checkEmits:
    return
  var name = ""
  for r in s.rest:
    if findUndeclaredEmit(r, s.decls, found, name):
      s.fail(owner & " emits `" & name & "` without declaring `emits " &
        name & "`", found)
      return
  for h in s.handlers:
    if findUndeclaredEmit(h.body, s.decls, found, name):
      s.fail(owner & " emits `" & name & "` without declaring `emits " &
        name & "`", found)
      return


proc kindIdent*(name: string): string = name & "Kind"

proc reemitCalls(n: NimNode): NimNode =
  if n.kind == nnkIdent and n.strVal == "reemit":
    return newCall(identNode("reemit"))
  result = copyNimNode(n)
  for c in n:
    result.add reemitCalls(c)

proc emitEventType*(dest: var seq[NimNode]; d: EventDecl; module: string) =
  let qualified = if module.len > 0: module & "." & d.name else: d.name
  let recList = newNimNode(nnkRecList)
  for f in d.fields:
    recList.add newTree(nnkIdentDefs, exported(f.name), f.typ.copyNimTree(),
      newEmptyNode())
  let objTy = newNimNode(nnkObjectTy).add(newEmptyNode(), newEmptyNode(),
    recList)
  dest.add newTree(nnkTypeSection,
    newTree(nnkTypeDef, exported(d.name), newEmptyNode(), objTy))
  dest.add newTree(nnkConstSection, newTree(nnkConstDef,
    exported(kindIdent(d.name)), newEmptyNode(),
    newCall(identNode("EventKind"), newLit(fnv1a(qualified)))))
  dest.add newCall(identNode("registerEventKind"),
    identNode(kindIdent(d.name)), newLit(qualified))
  let body = newStmtList(
    newVarStmt(identNode("evPayload"), identNode("ev")),
    newAssignment(identNode("result"),
      newCall(identNode("dispatchEvent"), identNode(kindIdent(d.name)),
        newLit(d.name), addrOf(identNode("evPayload")))))
  let params = newNimNode(nnkFormalParams).add(identNode("bool"))
  params.add newTree(nnkIdentDefs, identNode("ev"), identNode(d.name),
    newEmptyNode())
  dest.add routine(nnkProcDef, exported("emit"), params,
    pragmaList(identNode("discardable")), body)

proc emitEventFrame*(dest: var seq[NimNode]; s: EventSections;
                     frameName: string; idIdent: string) =
  ## handler closure if any, then pushEventFrame; rest in try/finally so pop
  ## always happens. idIdent="" = unkeyed frame.
  let handlerName = genSym(nskProc, "eventHandler")
  let kindParam = genSym(nskParam, "eventKind")
  let payloadParam = genSym(nskParam, "eventPayload")
  if s.handlers.len > 0:
    let ifChain = newNimNode(nnkIfStmt)
    for h in s.handlers:
      let onName = genSym(nskProc, "on" & h.name)
      let branch = newNimNode(nnkElifBranch).add(
        newCall(identNode("=="), kindParam,
          identNode(kindIdent(h.name))))
      let inner = newStmtList(
        newAssignment(identNode("result"), identNode("Consumed")))
      let hp = newNimNode(nnkFormalParams).add(newEmptyNode())
      hp.add newTree(nnkIdentDefs,
        identNode(if h.binding.len > 0: h.binding else: "evUnusedArg"),
        newTree(nnkVarTy, identNode(h.name)), newEmptyNode())
      inner.add routine(nnkProcDef, onName, hp,
        pragmaList(identNode("closure")), reemitCalls(h.body))
      inner.add newCall(onName,
        newTree(nnkBracketExpr,
          newTree(nnkCast, newTree(nnkPtrTy, identNode(h.name)),
            payloadParam)))
      branch.add inner
      ifChain.add branch
    let fp = newNimNode(nnkFormalParams).add(identNode("EventFlow"))
    fp.add newTree(nnkIdentDefs, kindParam,
      identNode("EventKind"), newEmptyNode())
    fp.add newTree(nnkIdentDefs, payloadParam,
      identNode("pointer"), newEmptyNode())
    let handlerBody = newStmtList(
      newAssignment(identNode("result"), identNode("Pass")), ifChain)
    dest.add routine(nnkProcDef, handlerName, fp,
      pragmaList(identNode("closure")), handlerBody)

  var push = newCall(identNode("pushEventFrame"), newLit(frameName),
    newLit(fnv1a(frameName)))
  if idIdent.len > 0:
    push.add identNode(idIdent)
  else:
    push.add newCall(identNode("WidgetId"))
  if s.handlers.len > 0:
    push.add handlerName
    let kinds = newNimNode(nnkBracket)
    for h in s.handlers:
      kinds.add identNode(kindIdent(h.name))
    push.add newTree(nnkPrefix, identNode("@"), kinds)
  dest.add push

  let restList = newStmtList()
  for r in s.rest:
    restList.add r.copyNimTree()
  dest.add newTree(nnkTryStmt, restList,
    newTree(nnkFinally, newStmtList(newCall(identNode("popEventFrame")))))

proc yieldsLayoutValue*(node: NimNode): bool =
  ## can this node yield a layout value? catches stmt-in-value-position early;
  ## otherwise compiler only says generated block "has no type"
  case node.kind
  of nnkAsgn, nnkLetSection, nnkVarSection, nnkConstSection, nnkDiscardStmt,
      nnkForStmt, nnkWhileStmt, nnkReturnStmt, nnkBreakStmt, nnkContinueStmt,
      nnkRaiseStmt, nnkCommentStmt, nnkProcDef, nnkFuncDef, nnkIteratorDef,
      nnkMacroDef, nnkTemplateDef, nnkTypeSection, nnkImportStmt,
      nnkExportStmt:
    result = false
  of nnkIfStmt, nnkWhenStmt:
    var hasElse = false
    result = node.len > 0
    for branch in node:
      if branch.kind == nnkElse:
        hasElse = true
      let branchBody = branch[^1]
      if branchBody.kind == nnkStmtList:
        if branchBody.len == 0:
          result = false
          break
        var last = branchBody[^1]
        for i in countdown(branchBody.len - 1, 0):
          if branchBody[i].kind != nnkCommentStmt:
            last = branchBody[i]
            break
        if not yieldsLayoutValue(last):
          result = false
          break
      elif not yieldsLayoutValue(branchBody):
        result = false
        break
    result = result and hasElse
  else:
    result = true

proc layoutStatementDescription*(node: NimNode): string =
  case node.kind
  of nnkAsgn: "an assignment"
  of nnkDiscardStmt: "`discard ...`"
  of nnkLetSection, nnkVarSection, nnkConstSection: "a declaration"
  of nnkIfStmt: "an `if` statement (no yielding `else` branch)"
  of nnkWhenStmt: "a `when` statement (no yielding `else` branch)"
  of nnkForStmt: "a `for` loop"
  of nnkWhileStmt: "a `while` loop"
  of nnkReturnStmt: "`return ...`"
  of nnkBreakStmt: "`break`"
  of nnkContinueStmt: "`continue`"
  of nnkRaiseStmt: "`raise ...`"
  else: "a statement"

