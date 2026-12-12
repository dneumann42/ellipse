## Standard Nim port of the nimony template plugin: the `widget` definition
## macro. Included into `ellipse/ui/widgetDsl`.
##
## Rewrites a widget definition
##
##   widget PageWrapper(title: string, rightAction: proc(): void,
##                      body: proc(): void):
##     ...
##     rightAction()
##     ...
##     body()
##
## into a pair of declarations:
##
##   proc PageWrapperImpl*(title: string,
##                         rightAction: proc(): void {.closure.} = emptySlot,
##                         body: proc(): void {.closure.} = emptySlot) = ...
##   template PageWrapper*(title: untyped = ..., rightAction: untyped = ...,
##                         body: untyped = ...): untyped =
##     block:
##       proc slotX(): void {.closure.} = body   # caller block spliced in
##       PageWrapperImpl(title, rightAction, slotX)
##
## The proc is the widget proper: slots are real closures and `slot()` in
## the implementation is a real call (conditional, repeated, any position).
## `PageWrapperImpl(...) do(): ...` works for callers that need no capture.
##
## The template adds the trailing-colon syntax:
##
##   PageWrapper(title = "Home", rightAction = renderAct):
##     textElement("This is the body")
##
## Named arguments bind to parameters by name, and the trailing block binds
## positionally to the last parameter (the `body` slot). Slot proctypes get
## `{.closure.}` injected so closure bodies and plain global procs both bind
## to them. The last declared parameter is treated as the block slot when
## its type is a proc type; `emptySlot` (declared next to the `widget`
## macro) backs the defaults.
##
## Value slots: a block slot may declare parameters --
##
##   widget TabbedView(id: WidgetId, tabs: seq[string],
##                     body: proc(tabIndex: int): void):
##     ...
##     body(picked)
##
## The generated slot proc carries the declared parameter list, so the
## caller's trailing block sees those names in scope. An omitted block uses
## a generated no-op with the same signature.
##
## Features are declared in a trailing pragma on the head, one entry
## per feature:
##
##   widget Toggle(label: string, on: bool) -> WidgetNode {.Focusable, Interactive.}:
##
## Supported features: `Focusable`, `Hot`, `Interactive`, `Container`
## (pragma spelling is case-insensitive).
##
## Focusable widgets: the `Focusable` feature
##     ...
##
## makes the widget a keyboard-focus stop (`ellipse/ui/gui`). The
## generated proc and template gain an `id: WidgetId` parameter (first)
## and a `tabIndex: int = 0` parameter (last before the block slot) unless
## the definition declares either itself, and the implementation opens with
## `registerFocus(id, tabIndex)` -- so the body can ask `focused(id)`,
## `gainedFocus(id)` or `keyActivated(id)`.
##
## Values and defaults: `widget Name(params) -> T:` gives the proc a return
## type and the template an `untyped` one, so `x = Name(...)` reads the
## widget's `result`. A parameter written `name = value` gets an inferred
## type and that default in both the proc and the template. A valued widget
## with a block slot leaves its slot proc in the caller's scope instead of
## a `block:`.
##
## Events (`ellipse/ui/events`): the body's top-level `emits Name(...)`
## lines and `event Name(e): ...` sections are lifted out (`meventgen`).
## Declared event types are generated ahead of the proc; every widget body
## opens an event frame -- keyed by `id` when the widget has an
## `id: WidgetId` -- that holds its handlers while the rest of the body
## runs. A direct `emit Name(...)` of an event the widget does not declare
## is a compile error.
##
## Hot widgets: the `Hot` feature (with or without `Focusable`)
##
##   widget StatusPill(label: string) {.Hot.}:
##     ...
##
## keeps the source exactly this small and generates the rest: a packed
## `NameParams` object, a library entry exported as `exportc
## "ellipseHot_Name"` -- the name the running app dlsyms -- and three
## `when defined(...)` shapes: the plain app compiles the body as usual;
## the hot app (`-d:ellipseHotApp`) turns `NameImpl` into pack-and-dispatch
## through the host callback installed with `setHotWidgetDispatch`; the
## library (`-d:ellipseHotLib`) compiles the body plus its entry. The body
## never lands in the hot app, so the library's fresh copy can never be
## interposed by the executable's stale one.
##
## Head shapes verified against the standard parser (see `meventgen`):
##   ObjConstr Name(field: T, ...), Call Name(), Ident Name. The feature
##   pragma wraps the head in a PragmaExpr, or the return type when a
##   `-> T` return is present: PragmaExpr(T, Pragma(features...)).
##
## Container widgets: the `Container` feature makes the first
## `openArray[...]` parameter collect a trailing block at the call site,
## one child expression per line:
##
##   widget Section(ui: var WidgetUi, title: string,
##                  children: openArray[WidgetNode]) -> WidgetNode {.Container.}:
##     ...
##
##   Section(ui, "Properties"):
##     CanvasReadout(ui)
##     Label(ui, "No selection", muted = true)
##
## The generated wrapper macro splices the block statements into a
## bracket passed for that parameter. Other parameters bind as usual
## (named, or positional skipping the container parameter), so
## `Modal(ui, key, title, footer = foot): ...` fills `body` from the
## block and `footer` by name. With no block, the parameter takes its
## explicit argument as before (a loop-built `seq` passes straight
## through) or `[]` when omitted. Block statements must be child
## expressions -- declarations and loops are errors; build a `seq` and
## pass it explicitly for dynamic children. `Container` cannot combine
## with `Interactive` (its trailing block means event handlers), `Hot`
## (packed params cannot carry the collected array), or a proc block
## slot.
{.push gcsafe.}


import std/[macros, strutils, envvars]
import ./meventgen

type
  WidgetParam = object
    name: string
    typ: NimNode        ## the declared type (nil for `name = value`)
    isSlot: bool        ## declared type is a proc type
    slotArgs: bool      ## slot proctype declares parameters (a *value slot*)
    filler: string      ## non-empty: the generated no-op name backing its default
    injected: string    ## non-empty: a macro-added param of this type ident
    zeroDefault: bool   ## defaults to `0` (the injected `tabIndex`)
    defaultVal: NimNode ## `name = value`: the default (type inferred)
    hasDefault: bool

type
  WidgetFeature = enum
    Focusable, Hot, Interactive, Container

proc featureOf(entry: NimNode): WidgetFeature =
  ## One pragma entry names a feature; spelling is case-insensitive, the
  ## capitalized form is canonical in sources.
  if entry.kind == nnkIdent:
    case entry.strVal.toLowerAscii
    of "focusable": return Focusable
    of "hot": return Hot
    of "interactive": return Interactive
    of "container": return Container
  error("widget: unsupported feature `" & entry.repr &
    "` (supported: Focusable, Hot, Interactive, Container)", entry)

proc stripFeaturePragma(n: NimNode): tuple[node: NimNode; pragma: NimNode] =
  if n.kind == nnkPragmaExpr and n.len >= 2 and n[1].kind == nnkPragma:
    (n[0], n[1])
  else:
    (n, nil)

proc isOpenArrayTy(n: NimNode): bool =
  n != nil and n.kind == nnkBracketExpr and n.len >= 2 and
    n[0].kind == nnkIdent and n[0].strVal == "openArray"

proc newIdent(s: string): NimNode = newIdentNode(s)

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
  ## Slot parameters and packed slot fields must accept caller closures.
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
  ## untyped parameter of the generated wrapper template. A plain block
  ## slot defaults to a *statement* (`emptySlot()`), since its argument
  ## lands in the closure proc's body; a *value* block slot defaults to
  ## the bare filler ident. Every other slot defaults to a bare proc
  ## ident. Non-slot parameters get `emptySlot()` so that omitting a
  ## required data argument fails with a type mismatch at the
  ## implementation call instead of silently binding the trailing block.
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
  ## A `name = value` default is authored in the widget's own scope -- the
  ## nimony kit judged defaults there, where parameter names are unbound.
  ## Standard nim binds every preceding parameter inside later defaults
  ## (and template instantiation substitutes parameter names inside
  ## inserted argument/default trees), so a default mentioning a word that
  ## is also a parameter name (`fontSize = activeTheme.text.control` under
  ## a `text` parameter) would be rewritten to the caller's argument.
  ## Such defaults are hoisted into a `default_<Widget>_<param>()` proc
  ## compiled in the widget module: identifiers resolve at the definition
  ## scope, the value is still computed at the call site -- the nimony
  ## semantics exactly.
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

proc interactivePrologue(uiName, idIdent, enabledName: string): seq[NimNode] =
  let enabledArg = if enabledName.len > 0: newIdent(enabledName)
                   else: newIdent("true")
  let sampled = newCall(newIdent("interactionOf"), newIdent(uiName),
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
  ## The sigmatch of a value-slot widget wrapper: named `name = value` arguments
  ## bind by name, the rest positionally, the trailing block to the slot; omitted
  ## parameters take the widget's defaults. The block lands inside the generated
  ## slot proc -- its declared parameter names are in the caller block's scope.
  ## The wrapper is a macro, not a template, because standard templates are
  ## capture-avoiding: they would carry the slot proc's declared parameters
  ## away from the caller's trailing block, and a genSym'd slot proc in a
  ## template body trips cgen.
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
  ## The sigmatch of a container widget wrapper: named arguments bind by
  ## name, positional arguments fill the remaining parameters in order,
  ## and the trailing block collects into a bracket for the container
  ## parameter -- one child expression per line. Without a block the
  ## container parameter takes its explicit argument (a loop-built seq
  ## passes straight through) or the generated `[]` default.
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
  let (outerNode, outerPragma) = stripFeaturePragma(h)
  h = outerNode
  if outerPragma != nil:
    for entry in outerPragma:
      features.incl featureOf(entry)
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
        features.incl featureOf(entry)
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
        (p.typ != nil and p.typ.kind == nnkIdent and
         p.typ.strVal == "WidgetId")):
      idIdent = "id"

  if interactive:
    let uiName = widgetUiParam(params)
    if hot:
      error(owner & ": `Interactive` cannot be combined with `Hot`", head)
    if blockSlot.len > 0:
      error(owner & ": `Interactive` cannot be combined with a block slot " &
        "(a trailing block would be ambiguous)", head)
    if uiName.len == 0:
      error(owner & ": `Interactive` needs a ui: var WidgetUi parameter", head)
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
        if uiName.len == 0:
          error("widget `" & name & "`: `watches` needs a `ui: var WidgetUi` parameter",
            statement)
        let call = newCall(newIdent("watch"), newIdent(uiName))
        for j in 1 ..< statement.len: call.add statement[j]
        sections.rest[i] = call
    var implBody = newStmtList()
    if focusable:
      implBody.add newCall(newIdent("registerFocus"), newIdent("id"),
        newIdent("tabIndex"))
      if uiName.len > 0:
        implBody.add newCall(newIdent("noteFocusStop"), newIdent(uiName), newIdent("id"))
    var frame: seq[NimNode] = @[]
    emitEventFrame(frame, sections, name, idIdent)
    for n in frame:
      implBody.add n
    let regioned = hasRet and uiName.len > 0 and retType.kind == nnkIdent and
      retType.strVal == "WidgetNode"
    if not regioned:
      result.add routine(nnkProcDef, exported(name & "Impl"), fp,
        newEmptyNode(), implBody)
    else:
      let bodyName = genSym(nskProc, name & "Body")
      result.add routine(nnkProcDef, bodyName, fp.copyNimTree, newEmptyNode(), implBody)
      let entry = genSym(nskLet, "widgetEntry")
      let value = genSym(nskLet, "widgetValue")
      let done = genSym(nskVar, "widgetDone")
      let ui = newIdent(uiName)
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

  if getEnv("WIDGET_DSL_DEBUG").len > 0:
    echo "=== generated for ", name
    echo result.repr
