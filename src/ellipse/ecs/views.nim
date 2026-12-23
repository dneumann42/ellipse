## Cached views and predicate queries.
##
## A View caches the ids of entities matching a component signature.
## The cache is validated by stamps (entity version, store epoch, and
## the version of every store the view mentions), so structural changes
## invalidate it automatically and precisely: adding a Velocity does
## not rebuild a view over Position+Health, but adding a Position
## does. Rebuilds scan the smallest relevant dense column and probe
## the others through their sparse indexes -- O(smallest column) plus
## O(1) probes, never a scan of every entity.
##
## Value writes through component vars do not change membership, so
## structural views stay correct. Predicate views, whose result
## depends on values, additionally need invalidate() after writes that
## can flip the predicate (or use the always-live filter macro).
##
## API shape: component types are passed as arguments (like ellipse's
## bundle.get(section, T)) and ids are injected at compile time by the
## componentKey macro; borrowed access is var T throughout -- no raw
## pointers anywhere in this API.

import std/[macros, sequtils, strutils, tables]
import ./core
import ./types

export types

proc freshView(w: Ecs, required, excluded: seq[uint32],
               predicate: proc(e: Entity, w: Ecs): bool {.closure.} = nil): View =
  ## Uncached view constructor (predicate views, and interning misses).
  View(ecs: w, required: required, excluded: excluded,
       predicate: predicate, cached: newSeq[Entity](),
       cachedEntityVersion: high(uint64), cachedStoreEpoch: high(uint64),
       cachedStoreVersions: newSeq[uint64](), dirty: true)

proc viewKey(required, excluded: seq[uint32]): string =
  result = newStringOfCap(required.len * 4 + excluded.len * 4 + 1)
  for id in required:
    result.add($id)
    result.add(',')
  result.add('|')
  for id in excluded:
    result.add($id)
    result.add(',')

proc internView(w: Ecs, required, excluded: seq[uint32]): View =
  ## The ecs's shared view for this signature, created on first use.
  ## Callers never register views: repeated makeView calls with the
  ## same required/excluded signature return the same cached view.
  let key = viewKey(required, excluded)
  if w.views.hasKey(key):
    return w.views[key]
  result = freshView(w, @required, @excluded, nil)
  w.views[key] = result

proc makeView*(w: Ecs, required, excluded: seq[uint32],
               predicate: proc(e: Entity, w: Ecs): bool {.closure.} = nil): View =
  ## Internal builder (also the expansion target of the view macro).
  ## Structural views (no predicate) are interned per ecs by
  ## signature and shared; predicate views are always fresh.
  if predicate.isNil:
    internView(w, required, excluded)
  else:
    freshView(w, required, excluded, predicate)

type
  TypedView*[T: tuple] = ref object
    ## view(ecs, A, B, C): typed handle over an interned View, any
    ## arity. Iterate it directly: for (e, a, b, c) in ecs.view(A, B, C).
    base*: View

proc viewBase*[T: tuple](v: TypedView[T]): View {.inline.} = v.base
proc viewBase*(v: View): View {.inline.} = v

proc andChain(parts: seq[NimNode]): NimNode =
  result = parts[0]
  for i in 1 ..< parts.len:
    result = newTree(nnkInfix, ident"and", result, parts[i])

proc dotCall(obj: NimNode; name: string): NimNode =
  nnkDotExpr.newTree(obj, ident(name))

macro viewYieldTuple*(w: untyped; e: untyped; T: typedesc): untyped =
  ## Internal plumbing for items(TypedView) (see EOF): builds the
  ## yield tuple (e, get(w, e, A), get(w, e, B), ...) for the
  ## concrete tuple type T at instantiation, or just e for an
  ## empty tuple. This is what makes direct iteration over
  ## ecs.view(A, B, C, ...) work at ANY arity: the generic
  ## iterator's yield type is inferred (auto) per instantiation
  ## from this tuple (see viewYieldType for the explicit var yield
  ## type), so no per-arity generated iterators and no .typed
  ## suffix are needed.
  var inner = T.getTypeInst()
  while inner.kind == nnkBracketExpr and inner.len > 1 and
      inner[0].strVal in ["typedesc", "typeDesc"]:
    inner = inner[1]
  result = nnkTupleConstr.newTree(copyNimTree(e))
  var any = false
  if inner.kind == nnkTupleConstr:
    for c in inner:
      any = true
      result.add(newCall(ident("get"), copyNimTree(w),
                         copyNimTree(e), freshType(c)))
  elif inner.kind == nnkTupleTy:
    for c in inner:
      any = true
      result.add(newCall(ident("get"), copyNimTree(w),
                         copyNimTree(e), freshType(c[1])))
  if not any:
    result = copyNimTree(e)

macro viewYieldType*(T: typedesc): untyped =
  ## Internal plumbing for items(TypedView): the explicit yield type
  ## (Entity, var A, var B, ...) for concrete tuple type T (bare
  ## Entity for the empty tuple). Explicit var element types are
  ## required: with auto, the inferred yield type is lent and
  ## yielded components cannot be mutated through the loop vars.
  var inner = T.getTypeInst()
  while inner.kind == nnkBracketExpr and inner.len > 1 and
      inner[0].strVal in ["typedesc", "typeDesc"]:
    inner = inner[1]
  result = nnkTupleConstr.newTree(ident("Entity"))
  var any = false
  if inner.kind == nnkTupleConstr:
    for c in inner:
      any = true
      result.add(newTree(nnkVarTy, freshType(c)))
  elif inner.kind == nnkTupleTy:
    for c in inner:
      any = true
      result.add(newTree(nnkVarTy, freshType(c[1])))
  if not any:
    result = ident("Entity")

proc genForEachLoop(wExpr: NimNode; types: seq[NimNode];
                    body: NimNode): NimNode =
  ## Statement: let f = body; for ent in w.makeView(ids): if has...: f(ent, get...)
  let loopVar = ident("ent")
  let fId = ident("f")
  var idsBracket = nnkBracket.newTree()
  for t in types:
    idsBracket.add(idCall(t))
  let nilNode = quote do: nil
  let makeViewCall = newCall(dotCall(copyNimTree(wExpr), "makeView"),
    newTree(nnkPrefix, ident"@", idsBracket),
    newCall(newTree(nnkBracketExpr, ident("newSeq"), ident("uint32"))),
    nilNode)
  var hasParts: seq[NimNode] = @[]
  let callBody = newCall(ident("f"), ident("ent"))
  for t in types:
    hasParts.add(newCall(ident("has"), copyNimTree(wExpr), ident("ent"),
                         copyNimTree(t)))
    callBody.add(newCall(ident("get"), copyNimTree(wExpr), ident("ent"),
                         copyNimTree(t)))
  let cond = andChain(hasParts)
  result = quote do:
    let `fId` = `body`
    for `loopVar` in `makeViewCall`:
      if `cond`:
        `callBody`

proc genForEachLoopView(vExpr: NimNode; types: seq[NimNode];
                        body: NimNode): NimNode =
  ## Statement: let f = body; let base = viewBase(v);
  ## for ent in base.items: if has(base.ecs, ...): f(ent, get...)
  let loopVar = ident("ent")
  let fId = ident("f")
  let baseId = ident("base")
  proc worldOfBase(): NimNode =
    nnkDotExpr.newTree(ident("base"), ident("ecs"))
  var hasParts: seq[NimNode] = @[]
  let callBody = newCall(ident("f"), ident("ent"))
  for t in types:
    hasParts.add(newCall(ident("has"), worldOfBase(), ident("ent"),
                         copyNimTree(t)))
    callBody.add(newCall(ident("get"), worldOfBase(), ident("ent"),
                         copyNimTree(t)))
  let cond = andChain(hasParts)
  let baseInit = newCall(ident("viewBase"), copyNimTree(vExpr))
  result = quote do:
    let `fId` = `body`
    let `baseId` = `baseInit`
    for `loopVar` in `baseId`.items:
      if `cond`:
        `callBody`

macro view*(w: Ecs, comps: varargs[untyped]): untyped =
  ## view(ecs, A, B, C): TypedView[tuple[A, B, C]] over the interned
  ## structural view for those components. Any arity.
  var idsBracket = nnkBracket.newTree()
  for c in comps:
    idsBracket.add(idCall(c))
  var tupleConstr = nnkTupleConstr.newTree()
  for c in comps:
    tupleConstr.add(c)
  let tupleType = newTree(nnkBracketExpr, ident("TypedView"), tupleConstr)
  let atIds = newTree(nnkPrefix, ident"@", idsBracket)
  result = quote do:
    `tupleType`(base: makeView(`w`, `atIds`, newSeq[uint32]()))

proc require*[T](v: View, id: uint32): View =
  ## Builder step: interned views are immutable, so requiring more
  ## returns the interned view for the extended signature instead of
  ## mutating this one. Predicate views clone fresh, keeping theirs.
  if id in v.required:
    return v
  var req = v.required
  req.add(id)
  if v.predicate.isNil:
    internView(v.ecs, req, v.excluded)
  else:
    freshView(v.ecs, req, v.excluded, v.predicate)

proc exclude*[T](v: View, id: uint32): View =
  if id in v.excluded:
    return v
  var exc = v.excluded
  exc.add(id)
  if v.predicate.isNil:
    internView(v.ecs, v.required, exc)
  else:
    freshView(v.ecs, v.required, exc, v.predicate)

proc typedViewTypeOf(v: NimNode): NimNode =
  ## If v denotes a TypedView (an expanded view() ObjConstr, or a
  ## variable of TypedView type), return a clean
  ## TypedView[tuple[...]] type node built from its component types;
  ## nil for plain Views. Used by require/exclude to preserve the
  ## typed wrapper through builder chains.
  proc fromTuple(inner: NimNode): NimNode =
    var tupleConstr = nnkTupleConstr.newTree()
    if inner.kind == nnkTupleConstr:
      for c in inner:
        tupleConstr.add(freshType(c))
    elif inner.kind == nnkTupleTy:
      for c in inner:
        tupleConstr.add(freshType(c[1]))
    else:
      return nil
    result = newTree(nnkBracketExpr, ident("TypedView"), tupleConstr)
  if v.kind == nnkObjConstr and v.len > 0 and
      v[0].kind == nnkBracketExpr and v[0].len > 1 and
      v[0][0].strVal == "TypedView":
    return fromTuple(v[0][1])
  var t = v.getType()
  while t.kind in {nnkRefTy, nnkPtrTy}:
    t = t[0]
  if t.kind == nnkBracketExpr and t.len > 1 and
      t[0].strVal == "TypedView":
    return fromTuple(t[1])
  result = nil

macro require*(v: untyped, kind: typedesc): untyped =
  ## Builder: additionally require a component. Chainable.
  ## TypedView in -> TypedView out (same component tuple, extended
  ## base view); plain View in -> plain View out.
  let base = newCall(newIdentNode("viewBase"), v)
  let reqCall = bracketCall("require", kind, base, idCall(kind))
  let tvType = typedViewTypeOf(v)
  if tvType.isNil:
    result = reqCall
  else:
    result = quote do:
      `tvType`(base: `reqCall`)

macro exclude*(v: untyped, kind: typedesc): untyped =
  ## Builder: additionally exclude a component. Chainable.
  ## TypedView in -> TypedView out (same component tuple, extended
  ## base view); plain View in -> plain View out.
  let base = newCall(newIdentNode("viewBase"), v)
  let excCall = bracketCall("exclude", kind, base, idCall(kind))
  let tvType = typedViewTypeOf(v)
  if tvType.isNil:
    result = excCall
  else:
    result = quote do:
      `tvType`(base: `excCall`)

# ---------------------------------------------------------------------------
# Predicate views: *For impls + do-block macro front end
# ---------------------------------------------------------------------------

proc withPredicateImpl*[T](w: Ecs,
    pred: proc(e: Entity, c: var T): bool {.closure.}, id: uint32): View =
  result = freshView(w, @[id], @[],
    proc(e: Entity, w2: Ecs): bool {.closure.} =
      hasImpl[T](w2, e, id) and pred(e, getImpl[T](w2, e, id)))

proc withPredicateImpl*[A, B](w: Ecs,
    pred: proc(e: Entity, a: var A, b: var B): bool {.closure.},
    idA, idB: uint32): View =
  result = freshView(w, @[idA, idB], @[],
    proc(e: Entity, w2: Ecs): bool {.closure.} =
      hasImpl[A](w2, e, idA) and hasImpl[B](w2, e, idB) and
        pred(e, getImpl[A](w2, e, idA), getImpl[B](w2, e, idB)))

proc withPredicateImpl*[A, B, C](w: Ecs,
    pred: proc(e: Entity, a: var A, b: var B, c: var C): bool {.closure.},
    idA, idB, idC: uint32): View =
  result = freshView(w, @[idA, idB, idC], @[],
    proc(e: Entity, w2: Ecs): bool {.closure.} =
      hasImpl[A](w2, e, idA) and hasImpl[B](w2, e, idB) and
      hasImpl[C](w2, e, idC) and
        pred(e, getImpl[A](w2, e, idA), getImpl[B](w2, e, idB),
             getImpl[C](w2, e, idC)))

proc collectTypes(args: NimNode): tuple[types: seq[NimNode], body: NimNode] =
  for i in 0 ..< args.len - 1:
    result.types.add(args[i])
  result.body = args[^1]

macro withPredicate*(w: Ecs, args: varargs[untyped]): untyped =
  ## withPredicate(ecs, Health) do (e, h): bool
  ## withPredicate(ecs, Health, Mana) do (e, h, m): bool
  if args.len < 2:
    error("withPredicate needs at least one component type and a predicate", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, true)
  let call = newTree(nnkBracketExpr, newIdentNode("withPredicateImpl"))
  for t in types:
    call.add(t)
  var callArgs = @[w, body]
  for t in types:
    callArgs.add(idCall(t))
  result = newCall(call, callArgs)

# ---------------------------------------------------------------------------
# Cache validation / rebuild
# ---------------------------------------------------------------------------

proc storeStamp(w: Ecs, id: uint32): uint64 {.inline.} =
  let store = w.storeForId(id)
  if store.isNil: high(uint64) else: store.version

proc currentStamps(v: View): seq[uint64] =
  result = newSeq[uint64]()
  for id in v.required:
    result.add(v.ecs.storeStamp(id))
  for id in v.excluded:
    result.add(v.ecs.storeStamp(id))

proc isStale(v: View): bool =
  if v.dirty:
    return true
  let w = v.ecs
  # A bare spawn/destroy cannot change membership of a view that
  # requires components (the entity has none yet / its components were
  # removed through their stores, bumping those stamps); it only
  # matters for the all-entities view.
  if v.required.len == 0 and v.cachedEntityVersion != w.entityVersion:
    return true
  if v.cachedStoreEpoch != w.storeEpoch:
    return true
  let stamps = v.currentStamps()
  if stamps.len != v.cachedStoreVersions.len:
    return true
  for i in 0 ..< stamps.len:
    if stamps[i] != v.cachedStoreVersions[i]:
      return true
  result = false

proc rebuild(v: View) =
  let w = v.ecs
  v.cached.setLen(0)
  inc v.rebuilds
  if v.required.len == 0:
    for slot in w.aliveSlots:
      var ok = true
      for id in v.excluded:
        let store = w.storeForId(id)
        if not store.isNil and store.hasSlot(slot):
          ok = false
          break
      if not ok:
        continue
      let e = packEntity(slot, w.slotGen[int(slot)])
      if v.predicate.isNil or v.predicate(e, w):
        v.cached.add(e)
  else:
    var driverIdx = -1
    var driverSize = high(int)
    for i, id in v.required:
      let store = w.storeForId(id)
      let size = if store.isNil: -1 else: store.dense.len
      if size < driverSize:
        driverSize = size
        driverIdx = i
    if driverSize > 0:
      let driver = w.storeForId(v.required[driverIdx])
      for slot in driver.dense:
        var ok = true
        for i, id in v.required:
          if i == driverIdx:
            continue
          let store = w.storeForId(id)
          if store.isNil or not store.hasSlot(slot):
            ok = false
            break
        if ok:
          for id in v.excluded:
            let store = w.storeForId(id)
            if not store.isNil and store.hasSlot(slot):
              ok = false
              break
        if ok:
          let e = packEntity(slot, w.slotGen[int(slot)])
          if v.predicate.isNil or v.predicate(e, w):
            v.cached.add(e)
  v.cachedStoreVersions = v.currentStamps()
  v.cachedEntityVersion = w.entityVersion
  v.cachedStoreEpoch = w.storeEpoch
  v.dirty = false

proc refresh*(v: View) {.inline.} =
  ## Rebuild the cache iff a relevant structural change happened since
  ## the last rebuild (or invalidate() was called). O(1) when fresh.
  if v.isStale():
    v.rebuild()

proc invalidate*(v: View) =
  ## Force the next access to rebuild. Needed after writing component
  ## values in a way that can change a predicate view's result;
  ## structural changes invalidate views automatically.
  v.dirty = true

iterator items*(v: View): Entity =
  ## Iterate the cached matching ids. Structural mutation of the ecs
  ## during iteration is not supported (the list is a snapshot until
  ## the next refresh); writing through component vars is fine.
  v.refresh()
  for i in 0 ..< v.cached.len:
    yield v.cached[i]

proc entities*(v: View): seq[Entity] =
  ## The cached matching ids (a seq header over the cache buffer;
  ## valid until the next structural change to a mentioned component
  ## or invalidate(), which rebuilds the cache in place).
  v.refresh()
  result = v.cached

proc len*(v: View): int {.inline.} =
  v.refresh()
  v.cached.len

proc contains*(v: View, e: Entity): bool =
  ## Linear membership test over the cache; for O(1) membership use
  ## has(ecs, e, T) style probes instead.
  v.refresh()
  for cand in v.cached:
    if cand == e:
      return true
  result = false

# ---------------------------------------------------------------------------
# Typed iteration is direct: items(TypedView) at EOF yields
# (Entity, var A, var B, ...) for ecs.view(A, B, ...) at any arity.
# There is deliberately no .typed suffix and no typedView wrapper:
# the view IS the iterable.
# ---------------------------------------------------------------------------


# ---------------------------------------------------------------------------
# forEach callbacks
# ---------------------------------------------------------------------------

macro forEach*(w: Ecs, args: varargs[untyped]): untyped =
  ## forEach(ecs, Position, Velocity) do (e, p, v): ...
  if args.len < 2:
    error("forEach needs at least one component type and a body", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, false)
  result = genForEachLoop(w, types, body)

macro forEach*(v: untyped, args: varargs[untyped]): untyped =
  ## forEach(view, Position, Velocity) do (e, p, v): ...
  ## (view may be a plain View or a TypedView wrapper)
  if args.len < 2:
    error("forEach needs at least one component type and a body", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, false)
  result = genForEachLoopView(v, types, body)

# ---------------------------------------------------------------------------
# Live (uncached) predicate filters: always current, no invalidation
# semantics to reason about. The scan itself goes through a throwaway
# structural view, so it costs O(smallest dense column) per call.
# ---------------------------------------------------------------------------

proc filterImpl*[A](w: Ecs,
                   pred: proc(e: Entity, a: var A): bool {.closure.},
                   id: uint32): seq[Entity] =
  result = newSeq[Entity]()
  for e in w.makeView(@[id], @[], nil):
    if hasImpl[A](w, e, id) and pred(e, getImpl[A](w, e, id)):
      result.add(e)

proc filterImpl*[A, B](w: Ecs,
    pred: proc(e: Entity, a: var A, b: var B): bool {.closure.},
    idA, idB: uint32): seq[Entity] =
  result = newSeq[Entity]()
  for e in w.makeView(@[idA, idB], @[], nil):
    if hasImpl[A](w, e, idA) and hasImpl[B](w, e, idB) and
       pred(e, getImpl[A](w, e, idA), getImpl[B](w, e, idB)):
      result.add(e)

macro filter*(w: Ecs, args: varargs[untyped]): untyped =
  ## filter(ecs, Health) do (e, h): bool   -- live, uncached.
  if args.len < 2:
    error("filter needs at least one component type and a predicate", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, true)
  let call = newTree(nnkBracketExpr, newIdentNode("filterImpl"))
  for t in types:
    call.add(t)
  var callArgs = @[w, body]
  for t in types:
    callArgs.add(idCall(t))
  result = newCall(call, callArgs)

iterator items*[T: tuple](v: TypedView[T]): viewYieldType(T) =
  ## Direct typed iteration over ecs.view(A, B, ...): yields
  ## (entity, var A, var B, ...) at any arity; view() with no types
  ## yields bare entities. Membership in the underlying structural
  ## view guarantees every required component is present, so the
  ## gets need no has-probes.
  for ent in v.base.items:
    yield viewYieldTuple(v.base.ecs, ent, T)

proc len*[T: tuple](v: TypedView[T]): int {.inline.} = v.base.len
proc entities*[T: tuple](v: TypedView[T]): seq[Entity] = v.base.entities
proc contains*[T: tuple](v: TypedView[T]; e: Entity): bool =
  v.base.contains(e)
proc `==`*[T: tuple](a, b: TypedView[T]): bool {.inline.} =
  a.base == b.base
proc refresh*[T: tuple](v: TypedView[T]) {.inline.} = v.base.refresh()
proc rebuilds*[T: tuple](v: TypedView[T]): int {.inline.} = v.base.rebuilds
proc invalidate*[T: tuple](v: TypedView[T]) {.inline.} = v.base.invalidate()

