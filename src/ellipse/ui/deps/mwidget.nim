## std nim port of nimony `widget` plugin (included by widgetDsl).
## `widget Name(params) -> T {.Feat.}: body` -> real NameImpl proc (slots
## are closures: slot() is a normal call) + Name wrapper splicing the
## trailing block into the last proc param:
##
##   widget Page(title: string, body: proc(): void): ... body()
##   Page("Home"): textElement(...)
##
## block binds positionally to last proc param, named args by name.
## value slot (proc w/ params): block sees those names, omitted = no-op filler.
##
## editing gotchas:
## - macro not template: templates are capture-avoiding, would steal slot
##   params from caller block; genSym slot proc in template trips cgen.
## - colliding defaults (`fontSize = x.text...` under a `text` param) hoisted
##   to default_<Widget>_<param>(): std nim + template substitution would
##   otherwise rewrite names to the caller's arg. see wrapCollidingDefaults.
## - missing args default to emptySlot()/filler so error hits Impl call,
##   not silently bind the block. see emitSlotParam.
## - Focusable injects id (first) + tabIndex=0 (pre-block) unless declared.
## - Hot: body stays out of app binary. HotApp packs + dispatches, HotLib
##   builds body + exportc "ellipseHot_Name" (dlsym'd by app). body compiled
##   into exe would let its stale copy interpose the lib's fresh one.
##   Hot returns void/bool only.
## - Container: first openArray[...] takes block as @[...], 1 child/line.
##   no block = explicit arg (seq ok) or []. decls/loops in block error.
##   no Interactive/Hot/block-slot combos: block meaning / packed array clash.
## - Interactive: block = handlers only, needs ui+id, no Hot/block slot.
##   prologue emits Pressed/Released/Hover/Focus; declaring them optional.
## - `name = value`: inferred type + default both sides. `-> T`: T on proc,
##   untyped on wrapper so `x = Name(...)` reads result (valued widget w/
##   slot leaves slot proc in caller scope, no block:).
## - events lifted by meventgen; undeclared emit = compile error, frame by id.
## - feature pragma case-insensitive; parser wraps head, or the `-> T` return.
{.push gcsafe.}


import std/[macros, strutils, envvars]
import ./meventgen

type
  WidgetParam = object
    name: string
    typ: NimNode
    isSlot: bool
    slotArgs: bool
    filler: string
    injected: string
    zeroDefault: bool
    defaultVal: NimNode
    hasDefault: bool

type
  WidgetFeature = enum
    Focusable, Hot, Interactive, Container, Region

proc featureOf(entry: NimNode): WidgetFeature =
  ## case-insensitive; capitalized spelling canonical in sources
  if entry.kind == nnkIdent:
    case entry.strVal.toLowerAscii
    of "focusable": return Focusable
    of "hot": return Hot
    of "interactive": return Interactive
    of "container": return Container
    of "region": return Region
  error("widget: unsupported feature `" & entry.repr &
    "` (supported: Focusable, Hot, Interactive, Container, Region)", entry)

proc stripFeaturePragma(n: NimNode): tuple[node: NimNode; pragma: NimNode] =
  if n.kind == nnkPragmaExpr and n.len >= 2 and n[1].kind == nnkPragma:
    (n[0], n[1])
  else:
    (n, nil)

proc isOpenArrayTy(n: NimNode): bool =
  n != nil and n.kind == nnkBracketExpr and n.len >= 2 and
    n[0].kind == nnkIdent and n[0].strVal == "openArray"

proc newIdent(s: string): NimNode = newIdentNode(s)

proc catKeyOf(n: NimNode): string =
  if n.kind in {nnkExprColonExpr, nnkExprEqExpr, nnkCall} and n.len >= 2 and
      n[0].kind == nnkIdent:
    return n[0].strVal.toLowerAscii
  ""

proc catLitOf(n: NimNode): string =
  if n.kind in {nnkExprColonExpr, nnkExprEqExpr} and n.len >= 2 and
      n[1].kind == nnkStrLit:
    return n[1].strVal
  if n.kind == nnkCall and n.len >= 2 and n[1].kind == nnkStrLit:
    return n[1].strVal
  ""

proc categoryOf(entry: NimNode): tuple[handled: bool, cat: string] =
  ## category = "controls" or category("controls") pragma entry;
  ## case-insensitive key. Anything else is a feature entry.
  if catKeyOf(entry) == "category":
    let cat = catLitOf(entry)
    if cat.len == 0:
      error("widget: category needs a string literal, e.g. " &
        "category = \"controls\"", entry)
    return (true, cat)
  (false, "")

proc strSeqNode(items: seq[string]): NimNode =
  var bracket = newNimNode(nnkBracket)
  for s in items:
    bracket.add newLit(s)
  newTree(nnkPrefix, newIdent("@"), bracket)

proc paramSpecsNode(params: seq[WidgetParam]): NimNode =
  var bracket = newNimNode(nnkBracket)
  for p in params:
    bracket.add newTree(nnkObjConstr, newIdent("WidgetParamSpec"),
      newTree(nnkExprColonExpr, newIdent("name"), newLit(p.name)),
      newTree(nnkExprColonExpr, newIdent("typ"),
        newLit(if p.typ != nil and p.typ.kind != nnkEmpty: p.typ.repr else: "")),
      newTree(nnkExprColonExpr, newIdent("hasDefault"), newLit(p.hasDefault)),
      newTree(nnkExprColonExpr, newIdent("defaultText"),
        newLit(if p.hasDefault and p.defaultVal != nil: p.defaultVal.repr
               elif p.hasDefault and p.typ != nil: p.typ.repr
               else: "")),
      newTree(nnkExprColonExpr, newIdent("isSlot"), newLit(p.isSlot)),
      newTree(nnkExprColonExpr, newIdent("injected"),
        newLit(p.injected.len > 0)))
  newTree(nnkPrefix, newIdent("@"), bracket)

proc exported(name: string): NimNode =
  newTree(nnkPostfix, newIdent("*"), newIdent(name))

proc pragmaList(n: varargs[NimNode]): NimNode =
  result = newNimNode(nnkPragma)
  for x in n:
    result.add x

proc addrOf(n: NimNode): NimNode =
  newTree(nnkCommand, newIdent("addr"), n)

proc routine(kind: NimNodeKind, name: NimNode, params, pragmas,
             body: NimNode): NimNode =
  newTree(kind, name, newEmptyNode(), newEmptyNode(), params, pragmas,
    newEmptyNode(), body)

proc isProcTy(n: NimNode): bool = n.kind == nnkProcTy

proc slotParamsOf(t: NimNode): NimNode =
  for c in t:
    if c.kind == nnkFormalParams:
      return c
  return nil

proc proctypeHasParams(t: NimNode): bool =
  let p = slotParamsOf(t)
  p != nil and p.len > 1

proc withClosure(t: NimNode): NimNode =
  ## slots / packed fields need closure+gcsafe or caller closures won't bind
  result = t.copyNimTree
  var pragmas: NimNode = nil
  for i in 0 ..< result.len:
    if result[i].kind == nnkPragma:
      pragmas = result[i]
  if pragmas != nil:
    for p in pragmas:
      if p.kind == nnkIdent and p.strVal == "closure":
        var hasGcsafe = false
        for q in pragmas:
          if q.kind == nnkIdent and q.strVal == "gcsafe":
            hasGcsafe = true
        if not hasGcsafe:
          pragmas.add newIdent("gcsafe")
        return result
    pragmas.add newIdent("closure")
    pragmas.add newIdent("gcsafe")
  elif result.len > 1:
    result[result.len - 1] = pragmaList(newIdent("closure"), newIdent("gcsafe"))
  else:
    result.add pragmaList(newIdent("closure"), newIdent("gcsafe"))

proc paramType(p: WidgetParam): NimNode =
  if p.injected.len > 0:
    newIdent(p.injected)
  elif p.isSlot:
    withClosure(p.typ)
  else:
    p.typ.copyNimTree

proc emitSlotFiller(dest: var seq[NimNode]; p: WidgetParam) =
  let fp = newNimNode(nnkFormalParams).add(newIdent("void"))
  let pp = slotParamsOf(p.typ)
  if pp != nil:
    for i in 1 ..< pp.len:
      fp.add pp[i].copyNimTree
  dest.add routine(nnkProcDef, exported(p.filler), fp, newEmptyNode(),
    newStmtList(newTree(nnkDiscardStmt, newEmptyNode())))

proc emitParam(dest: NimNode; p: WidgetParam) =
  var defs = newTree(nnkIdentDefs, newIdent(p.name))
  if p.injected.len > 0:
    defs.add newIdent(p.injected)
  elif p.hasDefault:
    defs.add newEmptyNode()
  else:
    defs.add p.paramType
  if p.isSlot:
    defs.add newIdent(if p.filler.len > 0: p.filler else: "emptySlot")
  elif p.zeroDefault:
    defs.add newLit(0)
  elif p.hasDefault:
    defs.add p.defaultVal.copyNimTree
  else:
    defs.add newEmptyNode()
  dest.add defs

proc emitSlotParam(dest: NimNode; p: WidgetParam; isBlockSlot: bool) =
  ## plain block slot defaults to emptySlot() stmt, value slot to bare filler,
  ## other slots to bare proc ident. non-slots get emptySlot() so a missing
  ## required arg errors at Impl call instead of silently eating the block.
  var defs = newTree(nnkIdentDefs, newIdent(p.name), newIdent("untyped"))
  if p.zeroDefault:
    defs.add newLit(0)
  elif p.hasDefault:
    defs.add p.defaultVal.copyNimTree
  elif p.isSlot and not isBlockSlot:
    defs.add newIdent(if p.filler.len > 0: p.filler else: "emptySlot")
  elif p.isSlot and p.filler.len > 0:
    defs.add newIdent(p.filler)
  else:
    defs.add newCall(newIdent("emptySlot"))
  dest.add defs

proc packedConstr(name: string; params: seq[WidgetParam]): NimNode =
  result = newTree(nnkObjConstr, newIdent(name & "Params"))
  for p in params:
    result.add newTree(nnkExprColonExpr, newIdent(p.name), newIdent(p.name))

proc emitImplShape(dest: var seq[NimNode]; name: string;
                   params: seq[WidgetParam]; hasRet: bool; callee: string;
                   viaWidget: bool) =
  let fp = newNimNode(nnkFormalParams)
  if hasRet:
    fp.add newIdent("bool")
  else:
    fp.add newEmptyNode()
  for p in params:
    emitParam(fp, p)
  let packed = newIdent("packed")
  var body = newStmtList(newVarStmt(packed, packedConstr(name, params)))
  if hasRet:
    var call: NimNode
    if viaWidget:
      call = newCall(newIdent("hotWidget"), newLit("ellipseHot_" & name),
                     newLit(name), addrOf(packed))
    else:
      call = newCall(newIdent(callee), addrOf(packed))
    if viaWidget:
      body.add newAssignment(newIdent("result"),
        newTree(nnkInfix, newIdent(">"), call, newLit(0)))
    else:
      body.add newAssignment(newIdent("result"), call)
  else:
    if viaWidget:
      body.add newTree(nnkDiscardStmt, newCall(newIdent("hotWidget"),
        newLit("ellipseHot_" & name), newLit(name), addrOf(packed)))
    else:
      body.add newCall(newIdent(callee), addrOf(packed))
  dest.add routine(nnkProcDef, exported(name & "Impl"), fp, newEmptyNode(),
    body)

proc emitHotDrawProc(dest: var seq[NimNode]; name: string;
                     params: seq[WidgetParam]; hasRet: bool;
                     focusable: bool; sections: EventSections;
                     idIdent: string) =
  let fp = newNimNode(nnkFormalParams)
  fp.add if hasRet: newIdent("bool") else: newEmptyNode()
  fp.add newTree(nnkIdentDefs, newIdent("a"),
    newTree(nnkPtrTy, newIdent(name & "Params")), newEmptyNode())
  var body = newStmtList()
  for p in params:
    body.add newTree(nnkLetSection, newTree(nnkIdentDefs, newIdent(p.name),
      newEmptyNode(), newTree(nnkDotExpr, newIdent("a"), newIdent(p.name))))
  if focusable:
    body.add newCall(newIdent("registerFocus"), newIdent("id"),
      newIdent("tabIndex"))
  var frame: seq[NimNode] = @[]
  emitEventFrame(frame, sections, name, idIdent)
  for n in frame:
    body.add n
  dest.add routine(nnkProcDef, newIdent(name.toLowerAscii[0 .. 0] &
    name[1 .. ^1] & "Draw"), fp, newEmptyNode(), body)

proc emitHotEntry(dest: var seq[NimNode]; name: string; hasRet: bool) =
  let draw = name.toLowerAscii[0 .. 0] & name[1 .. ^1] & "Draw"
  let fp = newNimNode(nnkFormalParams).add(newIdent("cint"))
  fp.add newTree(nnkIdentDefs, newIdent("args"), newIdent("pointer"),
    newEmptyNode())
  var body = newStmtList(newTree(nnkLetSection, newTree(nnkIdentDefs,
    newIdent("a"), newEmptyNode(), newTree(nnkCast,
      newTree(nnkPtrTy, newIdent(name & "Params")), newIdent("args")))))
  if hasRet:
    body.add newAssignment(newIdent("result"), newCall(newIdent("cint"),
      newCall(newIdent("ord"), newCall(newIdent(draw), newIdent("a")))))
  else:
    body.add newCall(newIdent(draw), newIdent("a"))
    body.add newAssignment(newIdent("result"), newLit(0))
  dest.add routine(nnkProcDef, newIdent(
      name.toLowerAscii[0 .. 0] & name[1 .. ^1] & "HotEntry"), fp,
    pragmaList(newIdent("cdecl"), newTree(nnkExprColonExpr,
      newIdent("exportc"), newLit("ellipseHot_" & name))), body)

proc emitHotScaffolding(dest: var seq[NimNode]; name: string;
                        params: seq[WidgetParam]; hasRet: bool;
                        focusable: bool; sections: EventSections;
                        idIdent: string) =
  let recList = newNimNode(nnkRecList)
  for p in params:
    recList.add newTree(nnkIdentDefs, newIdent(p.name), p.paramType,
      newEmptyNode())
  dest.add newTree(nnkTypeSection, newTree(nnkTypeDef,
    newIdent(name & "Params"), newEmptyNode(),
    newNimNode(nnkObjectTy).add(newEmptyNode(), newEmptyNode(), recList)))

  let appBranch = newNimNode(nnkElifBranch).add(
    newCall(newIdent("defined"), newIdent("ellipseHotApp")))
  var appBody: seq[NimNode] = @[]
  emitImplShape(appBody, name, params, hasRet, "", true)
  appBranch.add newStmtList(appBody)

  let elseNode = newNimNode(nnkElse)
  var elseBody: seq[NimNode] = @[]
  emitHotDrawProc(elseBody, name, params, hasRet, focusable, sections,
                  idIdent)
  var entryWhen: seq[NimNode] = @[]
  emitHotEntry(entryWhen, name, hasRet)
  elseBody.add newTree(nnkWhenStmt, newTree(nnkElifBranch,
    newCall(newIdent("defined"), newIdent("ellipseHotLib")),
    newStmtList(entryWhen)))
  emitImplShape(elseBody, name, params, hasRet,
    name.toLowerAscii[0 .. 0] & name[1 .. ^1] & "Draw", false)
  elseNode.add newStmtList(elseBody)

  dest.add newTree(nnkWhenStmt, appBranch, elseNode)

proc parseParams(head: NimNode): seq[WidgetParam] =
  result = @[]
  for i in 1 ..< head.len:
    let c = head[i]
    if c.kind == nnkExprColonExpr and c[0].kind == nnkIdent:
      let typ = c[1]
      var p = WidgetParam(name: c[0].strVal, typ: typ, isSlot: isProcTy(typ))
      p.slotArgs = p.isSlot and proctypeHasParams(typ)
      result.add p
    elif c.kind == nnkExprEqExpr and c[0].kind == nnkIdent:
      result.add WidgetParam(name: c[0].strVal, typ: c[1],
                             defaultVal: c[1], hasDefault: true)
    else:
      result.add WidgetParam(name: "")

proc hasParam(params: seq[WidgetParam]; name: string): bool =
  for p in params:
    if p.name == name:
      return true
  return false

proc refsNames(n: NimNode; names: openArray[string]): bool =
  ## Field selectors count too: template scoping rewrites them.
  if n.kind == nnkIdent and n.strVal in names:
    return true
  for c in n:
    if refsNames(c, names):
      return true
  return false

proc wrapCollidingDefaults(name: string; params: var seq[WidgetParam];
                            helpers: var seq[NimNode]) =
  ## std nim binds earlier params inside later defaults (and template
  ## substitution rewrites names in inserted trees), so a default mentioning
  ## a param name (`x.text...` under a `text` param) captured the caller's
  ## arg. hoist those to default_<Widget>_<param>() in widget scope instead;
  ## value still computed at call site (nimony semantics).
  var paramNames: seq[string] = @[]
  for p in params:
    paramNames.add p.name
  for i in 0 ..< params.len:
    if params[i].hasDefault and refsNames(params[i].defaultVal, paramNames):
      let helper = "default_" & name & "_" & params[i].name
      let fp = newNimNode(nnkFormalParams).add(newIdent("auto"))
      helpers.add routine(nnkProcDef, newIdent(helper), fp, newEmptyNode(),
        newStmtList(params[i].defaultVal.copyNimTree()))
      params[i].defaultVal = newCall(newIdent(helper))

proc strParamsOf(t: NimNode): seq[string] =
  let pp = slotParamsOf(t)
  if pp != nil:
    for i in 1 ..< pp.len:
      let d = pp[i]
      if d.kind == nnkIdentDefs and d.len >= 2:
        result.add d[0].strVal & ": " & d[1].toStrLit.strVal

proc widgetUiParam(params: seq[WidgetParam]): string =
  for p in params:
    if result.len > 0:
      break
    if p.typ != nil:
      let base = if p.typ.kind == nnkVarTy: p.typ[0] else: p.typ
      if base.kind == nnkIdent and base.strVal == "WidgetUi":
        result = p.name

proc widgetEnabledParam(params: seq[WidgetParam]): string =
  for p in params:
    if result.len > 0:
      break
    if p.name == "enabled":
      result = p.name

proc argNamesAndDefaults(params: seq[WidgetParam];
                         containerParam = ""): tuple[names, defs: NimNode] =
  result.names = newTree(nnkBracket)
  result.defs = newTree(nnkBracket)
  for p in params:
    result.names.add newLit(p.name)
    if containerParam.len > 0 and p.name == containerParam and
        not p.hasDefault:
      result.defs.add newLit("[]")
    elif p.zeroDefault:
      result.defs.add newLit("0")
    elif p.hasDefault:
      result.defs.add newLit(p.defaultVal.toStrLit.strVal)
    elif p.isSlot:
      result.defs.add newLit(if p.filler.len > 0: p.filler else: "emptySlot")
    else:
      result.defs.add newLit("emptySlot()")

proc uiArgNode(uiName: string): NimNode =
  ## explicit ui param ident, or ambient currentUi() when hidden
  if uiName.len > 0: newIdent(uiName)
  else: newCall(newIdent("currentUi"))

proc interactivePrologue(uiName, idIdent, enabledName: string): seq[NimNode] =
  let enabledArg = if enabledName.len > 0: newIdent(enabledName)
                   else: newIdent("true")
  var uiNode = uiArgNode(uiName)
  if uiName.len == 0:
    ## var param needs an lvalue; park the ambient ref in a local var
    let sym = genSym(nskVar, "widgetUi")
    result.add newTree(nnkVarSection, newTree(nnkIdentDefs, sym,
      newEmptyNode(), uiNode))
    uiNode = sym
  let sampled = newCall(newIdent("interactionOf"), uiNode,
    newIdent(idIdent), enabledArg)
  result.add newTree(nnkLetSection, newTree(nnkIdentDefs,
    newIdent("interaction"), newEmptyNode(), sampled))
  for (field, eventName) in [("hoverEntered", "HoverEntered"),
      ("hoverLeft", "HoverLeft"), ("gainedFocus", "FocusGained"),
      ("lostFocus", "FocusLost"), ("activated", "Pressed"),
      ("releasedNow", "Released")]:
    let cond = newTree(nnkDotExpr, newIdent("interaction"), newIdent(field))
    let emitCall = newCall(newIdent("emit"), newCall(newIdent(eventName)))
    result.add newTree(nnkIfStmt, newTree(nnkElifBranch, cond,
      newStmtList(emitCall)))

proc bindWidgetArgs(items: seq[NimNode]; paramNames, defaults: openArray[string];
                    blockSlot = ""; blockArg: NimNode = nil): seq[NimNode] =
  var named: seq[(string, NimNode)] = @[]
  var pos: seq[NimNode] = @[]
  for x in items:
    if x.kind == nnkExprEqExpr and x.len >= 2 and x[0].kind == nnkIdent:
      named.add (x[0].strVal, x[1])
    else:
      pos.add x
  var pi = 0
  for i, pn in paramNames:
    var val: NimNode = nil
    for j in 0 ..< named.len:
      if named[j][0] == pn and named[j][1] != nil:
        val = named[j][1]
        named[j][1] = nil
        break
    if val == nil and pi < pos.len:
      if pn != blockSlot or blockArg == nil:
        val = pos[pi]
        inc pi
    if val == nil:
      if pn == blockSlot and blockArg != nil:
        val = blockArg
      else:
        val = parseExpr(defaults[i])
    result.add val
  for (name, value) in named:
    if value != nil:
      error("unknown or duplicate argument: " & name, value)
  if pi < pos.len:
    error("too many positional widget arguments", pos[pi])

proc ellipseInteractiveWidget*(args: NimNode; implName: string;
                               paramNames, defaults: openArray[string];
                               widgetName: string): NimNode =
  var items: seq[NimNode] = @[]
  for x in args:
    items.add x
  var blockArg: NimNode = nil
  if items.len > 0 and items[^1].kind == nnkStmtList:
    blockArg = items[^1]
    items.setLen(items.len - 1)
  let bound = bindWidgetArgs(items, paramNames, defaults)
  let implCall = newCall(newIdentNode(implName))
  for b in bound:
    implCall.add b
  if blockArg == nil:
    result = implCall
  else:
    let owner = "Interactive widget " & widgetName
    var sections = collectEventSections(blockArg, owner, allowEmits = false)
    if sections.error.len == 0:
      checkSections(sections, owner, checkEmits = false)
    if sections.error.len > 0:
      error(sections.error, sections.errorAt)
    if sections.decls.len > 0:
      error(owner & ": interactive block cannot contain emits declarations",
        blockArg)
    if sections.rest.len > 0:
      error(owner & ": interactive block may only contain event handlers; " &
        "wrap other statements in handleEvents", sections.rest[0])
    if sections.handlers.len == 0:
      error(owner & ": interactive block needs at least one event handler",
        blockArg)
    sections.rest = @[implCall]
    var frame: seq[NimNode] = @[]
    emitEventFrame(frame, sections, "handleEvents", "")
    result = newBlockStmt(newStmtList(frame))
    result.copyLineInfo(args)

proc ellipseWidgetSlots*(args: NimNode; implName: string;
    paramNames, defaults: openArray[string]; blockSlot: string;
    slotParams: openArray[string]; wrapBlock: bool): NimNode =
  ## macro not template (see header): capture-avoidance would steal slot
  ## params from caller block, genSym slot proc in template trips cgen.
  var items: seq[NimNode] = @[]
  for x in args:
    items.add x
  var blockArg: NimNode = nil
  if items.len > 0 and blockSlot.len > 0 and
      items[^1].kind == nnkStmtList:
    blockArg = items[^1]
    items.setLen(items.len - 1)
  let bound = bindWidgetArgs(items, paramNames, defaults, blockSlot, blockArg)
  let impl = newCall(newIdentNode(implName))
  if blockArg == nil:
    for b in bound:
      impl.add b
    return impl
  if bound[^1] != blockArg:
    error("the widget slot also received a named argument", blockArg)
  let slotSym = genSym(nskProc, "slot")
  let fp = newNimNode(nnkFormalParams).add(newIdentNode("void"))
  for sp in slotParams:
    let e = parseExpr(sp)
    fp.add newTree(nnkIdentDefs, e[0], e[1], newEmptyNode())
  let slotProc = routine(nnkProcDef, slotSym, fp,
    pragmaList(newIdent("closure"), newIdent("gcsafe")), newStmtList(blockArg))
  for i in 0 ..< bound.high:
    impl.add bound[i]
  impl.add slotSym
  let stmts = newStmtList(slotProc, impl)
  if wrapBlock:
    newTree(nnkBlockStmt, newEmptyNode(), stmts)
  else:
    stmts

proc ellipseWidgetContainer*(args: NimNode; implName: string;
    paramNames, defaults: openArray[string]; containerParam: string;
    widgetName: string): NimNode =
  ## trailing block -> @[...] for container param, 1 child/line. no block:
  ## explicit arg passes through (seq case) or generated [] default.
  var items: seq[NimNode] = @[]
  for x in args:
    items.add x
  var blockArg: NimNode = nil
  var children: NimNode = nil
  if items.len > 0 and items[^1].kind == nnkStmtList:
    blockArg = items[^1]
    items.setLen(items.len - 1)
    children = newNimNode(nnkBracket, blockArg)
    for stmt in blockArg:
      case stmt.kind
      of nnkCommentStmt:
        discard
      of nnkLetSection, nnkVarSection, nnkConstSection, nnkForStmt,
          nnkWhileStmt, nnkIfStmt, nnkWhenStmt, nnkDiscardStmt:
        error("widget `" & widgetName &
          "`: container block holds one child expression per line; " &
          "move declarations above the call, or build a seq and pass " &
          "it explicitly for dynamic children", stmt)
      else:
        children.add stmt
  let bound = bindWidgetArgs(items, paramNames, defaults, containerParam,
                               children)
  if blockArg != nil:
    var index = -1
    for i, pn in paramNames:
      if pn == containerParam:
        index = i
    if index < 0 or bound[index] != children:
      error("widget `" & widgetName & "`: the container children also " &
        "received an explicit `" & containerParam & "` argument",
        blockArg)
  let impl = newCall(newIdentNode(implName))
  for b in bound:
    impl.add b
  result = impl
  result.copyLineInfo(args)

macro widget*(head: untyped, body: untyped): untyped =
  var h = head
  var features: set[WidgetFeature] = {}
  if h.kind == nnkCommand and h.len == 2 and h[0].kind == nnkIdent:
    error("widget: features moved to a trailing pragma, e.g. " &
      "`widget Name(...) -> WidgetNode {.Focusable, Interactive.}:`", h)
  var category = "custom"
  let (outerNode, outerPragma) = stripFeaturePragma(h)
  h = outerNode
  if outerPragma != nil:
    for entry in outerPragma:
      let (isCat, cat) = categoryOf(entry)
      if isCat: category = cat
      else: features.incl featureOf(entry)
  var retType: NimNode = nil
  var hasRet = false
  if h.kind == nnkInfix and h[0].kind == nnkIdent and h[0].strVal == "->":
    retType = h[2]
    hasRet = true
    h = h[1]
    let (retNode, retPragma) = stripFeaturePragma(retType)
    retType = retNode
    if retPragma != nil:
      for entry in retPragma:
        let (isCat, cat) = categoryOf(entry)
        if isCat: category = cat
        else: features.incl featureOf(entry)
  let focusable = Focusable in features
  let hot = Hot in features
  let interactive = Interactive in features
  let container = Container in features
  var name = ""
  var params: seq[WidgetParam] = @[]
  case h.kind
  of nnkIdent:
    name = h.strVal
  of nnkCall, nnkObjConstr:
    if h[0].kind != nnkIdent:
      error("widget: expected `Name` or `Name(params)`", h)
    name = h[0].strVal
    params = parseParams(h)
  else:
    error("widget: expected `widget Name(params) -> T {.Features.}:`", h)
  if name.len == 0:
    error("widget: expected `widget Name(params): body`", h)
  for p in params:
    if p.name.len == 0 or (not p.hasDefault and p.typ.isNil) or
        p.typ.kind == nnkEmpty:
      error("widget `" & name & "`: every parameter needs a type or a " &
        "default: `name: Type` / `name = value`", head)

  if body.kind != nnkStmtList:
    error("widget `" & name & "`: expected an implementation body", body)

  let owner = "widget `" & name & "`"
  var sections = collectEventSections(body, owner, allowEmits = true)

  var blockSlot = ""
  if params.len > 0 and params[^1].isSlot:
    blockSlot = params[^1].name

  var containerParam = ""
  if container:
    for p in params:
      if isOpenArrayTy(p.typ):
        containerParam = p.name
        break
    if containerParam.len == 0:
      error(owner & ": `Container` needs an `openArray[...]` parameter " &
        "for the trailing block", head)
    if blockSlot.len > 0:
      error(owner & ": `Container` cannot combine with a proc block " &
        "slot (a trailing block would be ambiguous)", head)
    if interactive:
      error(owner & ": `Container` cannot combine with `Interactive` " &
        "(its trailing block holds event handlers)", head)
    if hot:
      error(owner & ": `Container` cannot combine with `Hot` " &
        "(packed params cannot carry the collected array)", head)

  for i in 0 ..< params.len:
    if params[i].slotArgs:
      params[i].filler = "emptySlot_" & name & "_" & params[i].name

  if focusable:
    var full: seq[WidgetParam] = @[]
    if not hasParam(params, "id"):
      full.add WidgetParam(name: "id", injected: "WidgetId")
    let addTab = not hasParam(params, "tabIndex")
    for i in 0 ..< params.len:
      if addTab and blockSlot.len > 0 and i == params.len - 1:
        full.add WidgetParam(name: "tabIndex", injected: "int",
                             zeroDefault: true)
      full.add params[i]
    if addTab and blockSlot.len == 0:
      full.add WidgetParam(name: "tabIndex", injected: "int",
                           zeroDefault: true)
    params = full

  var idIdent = ""
  for p in params:
    if p.name == "id" and (p.injected == "WidgetId" or
        (p.typ != nil and (p.typ.eqIdent("WidgetId") or
         (p.hasDefault and p.typ.kind == nnkCall and p.typ[0].eqIdent("WidgetId"))))):
      idIdent = "id"

  if interactive:
    let uiName = widgetUiParam(params)
    if hot:
      error(owner & ": `Interactive` cannot be combined with `Hot`", head)
    if blockSlot.len > 0:
      error(owner & ": `Interactive` cannot be combined with a block slot " &
        "(a trailing block would be ambiguous)", head)
    if idIdent.len == 0:
      error(owner & ": `Interactive` needs an id: WidgetId parameter " &
        "(declare one or add `Focusable`)", head)
    for eventName in ["Pressed", "Released", "HoverEntered", "HoverLeft",
        "FocusGained", "FocusLost"]:
      var declared = false
      for d in sections.decls:
        if d.name == eventName:
          declared = true
      if not declared:
        sections.decls.add EventDecl(name: eventName, declares: false,
          fields: @[], node: head)
    sections.rest = interactivePrologue(uiName, idIdent,
      widgetEnabledParam(params)) & sections.rest
  if sections.error.len == 0:
    checkSections(sections, owner, checkEmits = true)
  if sections.error.len > 0:
    error(sections.error, sections.errorAt)

  if hot and hasRet and not (retType.kind == nnkIdent and
      retType.strVal == "bool"):
    error("widget `" & name & "`: `Hot` widgets return nothing, or `bool` " &
      "through `Focusable` (packed returns cross the library boundary by " &
      "value)", head)

  var helpers: seq[NimNode] = @[]
  wrapCollidingDefaults(name, params, helpers)

  result = newStmtList()
  var declOut: seq[NimNode] = @[]
  for d in sections.decls:
    if d.declares:
      emitEventType(declOut, d, moduleNameOf(head.lineInfoObj))
  for n in declOut:
    result.add n
  for n in helpers:
    result.add n
  var fillers: seq[NimNode] = @[]
  for p in params:
    if p.slotArgs:
      emitSlotFiller(fillers, p)
  for n in fillers:
    result.add n

  if hot:
    if widgetUiParam(params).len > 0:
      error(owner & ": `Hot` widgets resolve ui ambiently; remove the " &
        "`ui: var WidgetUi` parameter", head)
    var scaffold: seq[NimNode] = @[]
    emitHotScaffolding(scaffold, name, params, hasRet, focusable, sections,
                       idIdent)
    for n in scaffold:
      result.add n
  else:
    let fp = newNimNode(nnkFormalParams)
    fp.add if hasRet: retType.copyNimTree() else: newEmptyNode()
    for p in params:
      emitParam(fp, p)
    let uiName = widgetUiParam(params)
    for i in 0 ..< sections.rest.len:
      let statement = sections.rest[i]
      if statement.kind == nnkCommand and statement[0].kind == nnkIdent and
          statement[0].strVal == "watches":
        var watchArg = uiArgNode(uiName)
        var watchInit: NimNode = nil
        if uiName.len == 0:
          let sym = genSym(nskVar, "widgetUi")
          watchInit = newTree(nnkVarSection, newTree(nnkIdentDefs, sym,
            newEmptyNode(), watchArg))
          watchArg = sym
        let call = newCall(newIdent("watch"), watchArg)
        for j in 1 ..< statement.len: call.add statement[j]
        sections.rest[i] = if watchInit == nil: call
          else: newTree(nnkBlockStmt, newEmptyNode(),
            newStmtList(watchInit, call))
    let isNodeWidget = hasRet and retType.kind == nnkIdent and
      retType.strVal == "WidgetNode"
    if isNodeWidget:
      ## last expression is the root node; wrap it in gui.build so bodies
      ## never write `ui.build:` themselves. explicit build kept.
      var lastIdx = -1
      for i, stmt in sections.rest:
        if stmt.kind != nnkCommentStmt:
          lastIdx = i
      if lastIdx < 0:
        error(owner & ": `-> WidgetNode` widget body has no layout " &
          "expression to return; end the body with the root node " &
          "(a layout call or node variable) -- the macro wraps it in " &
          "`gui.build` for you", head)
      let last = sections.rest[lastIdx]
      let headNode = if last.kind in {nnkCall, nnkCommand} and last.len > 0:
                       last[0] else: nil
      let isBuildCall = headNode != nil and
        ((headNode.kind == nnkIdent and headNode.strVal == "build") or
         (headNode.kind == nnkDotExpr and headNode.len >= 2 and
          headNode[^1].kind == nnkIdent and headNode[^1].strVal == "build"))
      if not isBuildCall:
        if not yieldsLayoutValue(last):
          let resultAssign = last.kind == nnkAsgn and last[0].kind == nnkIdent and
            last[0].strVal == "result"
          error(owner & ": the last statement must be the widget's root " &
            "layout expression, not " & layoutStatementDescription(last) &
            (if resultAssign: " (drop the `result =`: the macro wraps the " &
              "bare expression in `gui.build` and returns it)" else: "") &
            ". End the body with a bare layout call or node variable " &
            "(e.g. `box(...)`, `row([...])`, `SomeWidget(...)`); move " &
            "assignments and declarations above it", last)
        let guiRecv = if uiName.len > 0:
                        newTree(nnkDotExpr, newIdent(uiName), newIdent("gui"))
                      else:
                        newTree(nnkDotExpr, newCall(newIdent("currentUi")),
                          newIdent("gui"))
        let wrapped = newTree(nnkCommand,
          newTree(nnkDotExpr, guiRecv, newIdent("build")),
          newStmtList(last.copyNimTree()))
        wrapped.copyLineInfo(last)
        sections.rest[lastIdx] = wrapped
      when defined(ellipseEditorPreview):
        if container:
          sections.rest[lastIdx] = newCall(newIdent("markPreviewContainer"),
            sections.rest[lastIdx])
    var implBody = newStmtList()
    if focusable:
      implBody.add newCall(newIdent("registerFocus"), newIdent("id"),
        newIdent("tabIndex"))
      if uiName.len > 0:
        implBody.add newCall(newIdent("noteFocusStop"), newIdent(uiName), newIdent("id"))
      elif hasRet and retType.kind == nnkIdent and retType.strVal == "WidgetNode":
        ## gui-only modules (LayoutNode[string] widgets) have no context
        ## import; WidgetNode widgets live in context modules
        let sym = genSym(nskVar, "widgetUi")
        implBody.add newTree(nnkVarSection, newTree(nnkIdentDefs, sym,
          newEmptyNode(), newCall(newIdent("currentUi"))))
        implBody.add newCall(newIdent("noteFocusStop"), sym, newIdent("id"))
    var frame: seq[NimNode] = @[]
    emitEventFrame(frame, sections, name, idIdent)
    for n in frame:
      implBody.add n
    let regioned = isNodeWidget and (Region in features or uiName.len > 0)
    if not regioned:
      result.add routine(nnkProcDef, exported(name & "Impl"), fp,
        newEmptyNode(), implBody)
    else:
      let bodyName = genSym(nskProc, name & "Body")
      result.add routine(nnkProcDef, bodyName, fp.copyNimTree, newEmptyNode(), implBody)
      let entry = genSym(nskLet, "widgetEntry")
      let value = genSym(nskLet, "widgetValue")
      let done = genSym(nskVar, "widgetDone")
      let ui = genSym(nskVar, "widgetUi")
      let uiInit = newTree(nnkVarSection, newTree(nnkIdentDefs, ui.copyNimTree(),
        newEmptyNode(), uiArgNode(uiName)))
      let idArg = if idIdent.len > 0: newIdent(idIdent) else: newCall(newIdent("WidgetId"))
      let nameHash = newLit(fnv1a(name))
      let nameLabel = newLit(name)
      var call = newCall(bodyName)
      for p in params: call.add newIdent(p.name)
      let wrapper = quote do:
        `ui`.flushReads()
        let `entry` = `ui`.gui.runtime.enterWidget(`nameLabel`, uint32(`nameHash`), `idArg`)
        if not `entry`.run:
          return `ui`.gui.runtime.placeholder(`entry`)
        var `done` = false
        try:
          let `value` = `call`
          `done` = true
          `ui`.flushReads()
          result = `ui`.gui.runtime.leaveWidget(`entry`, `value`)
        finally:
          if not `done`:
            `ui`.flushReads()
            `ui`.gui.runtime.abortWidget(`entry`)
      wrapper.insert(0, uiInit)
      result.add routine(nnkProcDef, exported(name & "Impl"), fp, newEmptyNode(), wrapper)

  if containerParam.len > 0:
    let (names, defs) = argNamesAndDefaults(params, containerParam)
    let dispatch = newCall(newIdent("ellipseWidgetContainer"),
      newIdent("args"), newLit(name & "Impl"), names, defs,
      newLit(containerParam), newLit(name))
    let mp = newNimNode(nnkFormalParams).add(newIdent("untyped"))
    mp.add newTree(nnkIdentDefs, newIdent("args"),
      newTree(nnkBracketExpr, newIdent("varargs"), newIdent("untyped")),
      newEmptyNode())
    result.add routine(nnkMacroDef, exported(name), mp, newEmptyNode(),
      dispatch)
  elif blockSlot.len > 0:
    let (names, defs) = argNamesAndDefaults(params)
    let sps = newTree(nnkBracket)
    for p in params:
      if p.name == blockSlot:
        for s in strParamsOf(p.typ):
          sps.add newLit(s)
    let dispatch = newCall(newIdent("ellipseWidgetSlots"),
      newIdent("args"), newLit(name & "Impl"), names, defs,
      newLit(blockSlot), sps, newLit(not hasRet))
    let mp = newNimNode(nnkFormalParams).add(newIdent("untyped"))
    mp.add newTree(nnkIdentDefs, newIdent("args"),
      newTree(nnkBracketExpr, newIdent("varargs"), newIdent("untyped")),
      newEmptyNode())
    result.add routine(nnkMacroDef, exported(name), mp, newEmptyNode(),
      dispatch)
  elif interactive:
    let (names, defs) = argNamesAndDefaults(params)
    let dispatch = newCall(newIdent("ellipseInteractiveWidget"),
      newIdent("args"), newLit(name & "Impl"), names, defs, newLit(name))
    let mp = newNimNode(nnkFormalParams).add(newIdent("untyped"))
    mp.add newTree(nnkIdentDefs, newIdent("args"),
      newTree(nnkBracketExpr, newIdent("varargs"), newIdent("untyped")),
      newEmptyNode())
    result.add routine(nnkMacroDef, exported(name), mp, newEmptyNode(),
      dispatch)
  else:
    let tp = newNimNode(nnkFormalParams)
    tp.add if hasRet: newIdent("untyped") else: newEmptyNode()
    for p in params:
      emitSlotParam(tp, p, false)
    var call = newCall(newIdent(name & "Impl"))
    for p in params:
      call.add newIdent(p.name)
    result.add routine(nnkTemplateDef, exported(name), tp, newEmptyNode(),
      call)

  ## catalog registration: runs at module init of every widget definition,
  ## so uisnap (and tests) can enumerate widgets, categories, events, params
  var featNames: seq[string]
  for f in [Focusable, Hot, Interactive, Container, Region]:
    if f in features:
      featNames.add $f
  var eventNames: seq[string]
  for d in sections.decls:
    if d.name notin eventNames:
      eventNames.add d.name
  result.add newCall(newIdent("registerWidget"), newLit(name),
    newLit(category), newLit(moduleNameOf(head.lineInfoObj)),
    strSeqNode(featNames), strSeqNode(eventNames), paramSpecsNode(params))
  if getEnv("WIDGET_DSL_DEBUG").len > 0:
    echo "=== generated for ", name
    echo result.repr
