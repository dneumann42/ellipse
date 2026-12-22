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
## typeId macro; borrowed access is var T throughout -- no raw
## pointers anywhere in this API.

import std/macros
import ./core
import ./types

export types

proc makeView*(w: World, required, excluded: seq[uint32],
               predicate: proc(e: Entity, w: World): bool {.closure.} = nil): View =
  ## Internal builder (also the expansion target of the view macro).
  View(world: w, required: required, excluded: excluded,
       predicate: predicate, cached: newSeq[Entity](),
       cachedEntityVersion: high(uint64), cachedStoreEpoch: high(uint64),
       cachedStoreVersions: newSeq[uint64](), dirty: true)

type
  TypedView1*[A] = ref object
    ## view(world, A): typed handle over a View; iteration needs no
    ## repeated type list (see typed iterators below).
    base*: View
    idA*: uint32
  TypedView2*[A, B] = ref object
    base*: View
    idA*, idB*: uint32
  TypedView3*[A, B, C] = ref object
    base*: View
    idA*, idB*, idC*: uint32

proc viewBase*(v: View): View {.inline.} = v
proc viewBase*[A](v: TypedView1[A]): View {.inline.} = v.base
proc viewBase*[A, B](v: TypedView2[A, B]): View {.inline.} = v.base
proc viewBase*[A, B, C](v: TypedView3[A, B, C]): View {.inline.} = v.base

macro view*(w: World, comps: varargs[untyped]): untyped =
  ## view(world) / view(world, Position) / view(world, Position, Velocity)
  ## 1-3 components return a TypedView wrapper carrying the types, so
  ## chained iteration (v.typed) does not repeat the type list. Zero
  ## or 4+ components return the plain erased View (use forEach for
  ## typed access there).
  let ids = newTree(nnkBracket)
  for c in comps:
    ids.add(idCall(c))
  let atIds = newTree(nnkPrefix, newIdentNode("@"), ids)
  let baseCall = quote do: makeView(`w`, `atIds`, newSeq[uint32]())
  if comps.len == 0 or comps.len > 3:
    result = baseCall
  else:
    let wrapperName = "TypedView" & $comps.len
    let bracket = newTree(nnkBracketExpr, newIdentNode(wrapperName))
    for c in comps:
      bracket.add(c)
    result = newTree(nnkObjConstr, bracket)
    result.add(newTree(nnkExprColonExpr, newIdentNode("base"), baseCall))
    const fieldNames = ["idA", "idB", "idC"]
    for i, c in comps:
      let idNode = idCall(c)
      result.add(newTree(nnkExprColonExpr, newIdentNode(fieldNames[i]), idNode))

proc invalidate*(v: View) =
  ## Force the next access to rebuild. Needed after writing component
  ## values in a way that can change a predicate view's result;
  ## structural changes invalidate views automatically.
  v.dirty = true

proc requireFor*[T](v: View, id: uint32): View =
  if id notin v.required:
    v.required.add(id)
  v.invalidate()
  result = v

proc excludeFor*[T](v: View, id: uint32): View =
  if id notin v.excluded:
    v.excluded.add(id)
  v.invalidate()
  result = v

macro require*(v: untyped, kind: typedesc): untyped =
  ## Builder: additionally require a component. Chainable.
  ## Returns the plain View.
  let base = newCall(newIdentNode("viewBase"), v)
  result = bracketCall("requireFor", kind, base, idCall(kind))

macro exclude*(v: untyped, kind: typedesc): untyped =
  ## Builder: additionally exclude a component. Chainable.
  ## Returns the plain View.
  let base = newCall(newIdentNode("viewBase"), v)
  result = bracketCall("excludeFor", kind, base, idCall(kind))

# ---------------------------------------------------------------------------
# Predicate views: *For impls + do-block macro front end
# ---------------------------------------------------------------------------

proc withPredicateFor*[T](w: World,
    pred: proc(e: Entity, c: var T): bool {.closure.}, id: uint32): View =
  result = w.makeView(@[id], @[], nil)
  result.predicate = proc(e: Entity, w2: World): bool {.closure.} =
    hasFor[T](w2, e, id) and pred(e, getFor[T](w2, e, id))

proc withPredicateFor*[A, B](w: World,
    pred: proc(e: Entity, a: var A, b: var B): bool {.closure.},
    idA, idB: uint32): View =
  result = w.makeView(@[idA, idB], @[], nil)
  result.predicate = proc(e: Entity, w2: World): bool {.closure.} =
    hasFor[A](w2, e, idA) and hasFor[B](w2, e, idB) and
      pred(e, getFor[A](w2, e, idA), getFor[B](w2, e, idB))

proc withPredicateFor*[A, B, C](w: World,
    pred: proc(e: Entity, a: var A, b: var B, c: var C): bool {.closure.},
    idA, idB, idC: uint32): View =
  result = w.makeView(@[idA, idB, idC], @[], nil)
  result.predicate = proc(e: Entity, w2: World): bool {.closure.} =
    hasFor[A](w2, e, idA) and hasFor[B](w2, e, idB) and
    hasFor[C](w2, e, idC) and
      pred(e, getFor[A](w2, e, idA), getFor[B](w2, e, idB),
           getFor[C](w2, e, idC))

proc collectTypes(args: NimNode): tuple[types: seq[NimNode], body: NimNode] =
  for i in 0 ..< args.len - 1:
    result.types.add(args[i])
  result.body = args[^1]

macro withPredicate*(w: World, args: varargs[untyped]): untyped =
  ## withPredicate(world, Health) do (e, h): bool
  ## withPredicate(world, Health, Mana) do (e, h, m): bool
  if args.len < 2:
    error("withPredicate needs at least one component type and a predicate", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, true)
  let call = newTree(nnkBracketExpr, newIdentNode("withPredicateFor"))
  for t in types:
    call.add(t)
  var callArgs = @[w, body]
  for t in types:
    callArgs.add(idCall(t))
  result = newCall(call, callArgs)

# ---------------------------------------------------------------------------
# Cache validation / rebuild
# ---------------------------------------------------------------------------

proc storeStamp(w: World, id: uint32): uint64 {.inline.} =
  let store = w.storeForId(id)
  if store.isNil: high(uint64) else: store.version

proc currentStamps(v: View): seq[uint64] =
  result = newSeq[uint64]()
  for id in v.required:
    result.add(v.world.storeStamp(id))
  for id in v.excluded:
    result.add(v.world.storeStamp(id))

proc isStale(v: View): bool =
  if v.dirty:
    return true
  let w = v.world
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
  let w = v.world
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

iterator items*(v: View): Entity =
  ## Iterate the cached matching ids. Structural mutation of the world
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
  ## has(world, e, T) style probes instead.
  v.refresh()
  for cand in v.cached:
    if cand == e:
      return true
  result = false

# ---------------------------------------------------------------------------
# Typed iteration (macro to typedFor iterators yielding borrowed vars)
# ---------------------------------------------------------------------------

iterator typedFor*[A](v: View, id: uint32): (Entity, var A) =
  for e in v.items:
    if hasFor[A](v.world, e, id):
      yield (e, getFor[A](v.world, e, id))

iterator typedFor*[A, B](v: View, idA, idB: uint32): (Entity, var A, var B) =
  for e in v.items:
    if hasFor[A](v.world, e, idA) and hasFor[B](v.world, e, idB):
      yield (e, getFor[A](v.world, e, idA), getFor[B](v.world, e, idB))

iterator typedFor*[A, B, C](v: View, idA, idB, idC: uint32):
    (Entity, var A, var B, var C) =
  for e in v.items:
    if hasFor[A](v.world, e, idA) and hasFor[B](v.world, e, idB) and
       hasFor[C](v.world, e, idC):
      yield (e, getFor[A](v.world, e, idA), getFor[B](v.world, e, idB),
             getFor[C](v.world, e, idC))

macro typed*(w: World, kinds: varargs[untyped]): untyped =
  ## typed(world, Position, Velocity): iterate matching entities with
  ## borrowed vars, types listed once. Equivalent to
  ## world.view(Position, Velocity).typed (no-arg form below).
  let ids = newTree(nnkBracket)
  for k in kinds:
    ids.add(idCall(k))
  let atIds = newTree(nnkPrefix, newIdentNode("@"), ids)
  let baseCall = quote do: makeView(`w`, `atIds`, newSeq[uint32]())
  let call = newTree(nnkBracketExpr, newIdentNode("typedFor"))
  for k in kinds:
    call.add(k)
  var callArgs = @[baseCall]
  for k in kinds:
    callArgs.add(idCall(k))
  result = newCall(call, callArgs)

# Typed wrappers: no-arg typed iteration (types come from view()).

iterator items*[A](v: TypedView1[A]): Entity =
  for e in v.base.items:
    yield e
iterator items*[A, B](v: TypedView2[A, B]): Entity =
  for e in v.base.items:
    yield e
iterator items*[A, B, C](v: TypedView3[A, B, C]): Entity =
  for e in v.base.items:
    yield e

proc len*[A](v: TypedView1[A]): int {.inline.} = v.base.len
proc len*[A, B](v: TypedView2[A, B]): int {.inline.} = v.base.len
proc len*[A, B, C](v: TypedView3[A, B, C]): int {.inline.} = v.base.len

proc entities*[A](v: TypedView1[A]): seq[Entity] = v.base.entities
proc entities*[A, B](v: TypedView2[A, B]): seq[Entity] = v.base.entities
proc entities*[A, B, C](v: TypedView3[A, B, C]): seq[Entity] = v.base.entities

proc contains*[A](v: TypedView1[A], e: Entity): bool = v.base.contains(e)
proc contains*[A, B](v: TypedView2[A, B], e: Entity): bool = v.base.contains(e)
proc contains*[A, B, C](v: TypedView3[A, B, C], e: Entity): bool =
  v.base.contains(e)

proc refresh*[A](v: TypedView1[A]) {.inline.} = v.base.refresh()
proc refresh*[A, B](v: TypedView2[A, B]) {.inline.} = v.base.refresh()
proc refresh*[A, B, C](v: TypedView3[A, B, C]) {.inline.} = v.base.refresh()

proc rebuilds*[A](v: TypedView1[A]): int {.inline.} = v.base.rebuilds
proc rebuilds*[A, B](v: TypedView2[A, B]): int {.inline.} = v.base.rebuilds
proc rebuilds*[A, B, C](v: TypedView3[A, B, C]): int {.inline.} = v.base.rebuilds

proc invalidate*[A](v: TypedView1[A]) {.inline.} = v.base.invalidate()
proc invalidate*[A, B](v: TypedView2[A, B]) {.inline.} = v.base.invalidate()
proc invalidate*[A, B, C](v: TypedView3[A, B, C]) {.inline.} = v.base.invalidate()

iterator typed*[A](v: TypedView1[A]): (Entity, var A) =
  for e in v.base.items:
    if hasFor[A](v.base.world, e, v.idA):
      yield (e, getFor[A](v.base.world, e, v.idA))

iterator typed*[A, B](v: TypedView2[A, B]): (Entity, var A, var B) =
  for e in v.base.items:
    if hasFor[A](v.base.world, e, v.idA) and hasFor[B](v.base.world, e, v.idB):
      yield (e, getFor[A](v.base.world, e, v.idA),
             getFor[B](v.base.world, e, v.idB))

iterator typed*[A, B, C](v: TypedView3[A, B, C]): (Entity, var A, var B, var C) =
  for e in v.base.items:
    if hasFor[A](v.base.world, e, v.idA) and hasFor[B](v.base.world, e, v.idB) and
       hasFor[C](v.base.world, e, v.idC):
      yield (e, getFor[A](v.base.world, e, v.idA),
             getFor[B](v.base.world, e, v.idB),
             getFor[C](v.base.world, e, v.idC))

# ---------------------------------------------------------------------------
# forEach callbacks
# ---------------------------------------------------------------------------

proc forEachFor*[A](w: World,
                    body: proc(e: Entity, a: var A) {.closure.},
                    id: uint32) =
  for e in w.makeView(@[id], @[], nil):
    if hasFor[A](w, e, id):
      body(e, getFor[A](w, e, id))

proc forEachFor*[A, B](w: World,
                       body: proc(e: Entity, a: var A, b: var B) {.closure.},
                       idA, idB: uint32) =
  for e in w.makeView(@[idA, idB], @[], nil):
    if hasFor[A](w, e, idA) and hasFor[B](w, e, idB):
      body(e, getFor[A](w, e, idA), getFor[B](w, e, idB))

proc forEachFor*[A, B, C](w: World,
    body: proc(e: Entity, a: var A, b: var B, c: var C) {.closure.},
    idA, idB, idC: uint32) =
  for e in w.makeView(@[idA, idB, idC], @[], nil):
    if hasFor[A](w, e, idA) and hasFor[B](w, e, idB) and
       hasFor[C](w, e, idC):
      body(e, getFor[A](w, e, idA), getFor[B](w, e, idB),
           getFor[C](w, e, idC))

proc forEachFor*[A, B, C, D](w: World,
    body: proc(e: Entity, a: var A, b: var B, c: var C,
               d: var D) {.closure.},
    idA, idB, idC, idD: uint32) =
  for e in w.makeView(@[idA, idB, idC, idD], @[], nil):
    if hasFor[A](w, e, idA) and hasFor[B](w, e, idB) and
       hasFor[C](w, e, idC) and hasFor[D](w, e, idD):
      body(e, getFor[A](w, e, idA), getFor[B](w, e, idB),
           getFor[C](w, e, idC), getFor[D](w, e, idD))

proc forEachFor*[A](v: View,
                    body: proc(e: Entity, a: var A) {.closure.},
                    id: uint32) =
  for e in v:
    if hasFor[A](v.world, e, id):
      body(e, getFor[A](v.world, e, id))

proc forEachFor*[A, B](v: View,
                       body: proc(e: Entity, a: var A, b: var B) {.closure.},
                       idA, idB: uint32) =
  for e in v:
    if hasFor[A](v.world, e, idA) and hasFor[B](v.world, e, idB):
      body(e, getFor[A](v.world, e, idA), getFor[B](v.world, e, idB))

proc forEachFor*[A, B, C](v: View,
    body: proc(e: Entity, a: var A, b: var B, c: var C) {.closure.},
    idA, idB, idC: uint32) =
  for e in v:
    if hasFor[A](v.world, e, idA) and hasFor[B](v.world, e, idB) and
       hasFor[C](v.world, e, idC):
      body(e, getFor[A](v.world, e, idA), getFor[B](v.world, e, idB),
           getFor[C](v.world, e, idC))

macro forEach*(w: World, args: varargs[untyped]): untyped =
  ## forEach(world, Position, Velocity) do (e, p, v): ...
  if args.len < 2:
    error("forEach needs at least one component type and a body", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, false)
  let call = newTree(nnkBracketExpr, newIdentNode("forEachFor"))
  for t in types:
    call.add(t)
  var callArgs = @[w, body]
  for t in types:
    callArgs.add(idCall(t))
  result = newCall(call, callArgs)

macro forEach*(v: untyped, args: varargs[untyped]): untyped =
  ## forEach(view, Position, Velocity) do (e, p, v): ...
  ## (view may be a plain View or a TypedView wrapper)
  if args.len < 2:
    error("forEach needs at least one component type and a body", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, false)
  let call = newTree(nnkBracketExpr, newIdentNode("forEachFor"))
  for t in types:
    call.add(t)
  let base = newCall(newIdentNode("viewBase"), v)
  var callArgs = @[base, body]
  for t in types:
    callArgs.add(idCall(t))
  result = newCall(call, callArgs)

# ---------------------------------------------------------------------------
# Live (uncached) predicate filters: always current, no invalidation
# semantics to reason about. The scan itself goes through a throwaway
# structural view, so it costs O(smallest dense column) per call.
# ---------------------------------------------------------------------------

proc filterFor*[A](w: World,
                   pred: proc(e: Entity, a: var A): bool {.closure.},
                   id: uint32): seq[Entity] =
  result = newSeq[Entity]()
  for e in w.makeView(@[id], @[], nil):
    if hasFor[A](w, e, id) and pred(e, getFor[A](w, e, id)):
      result.add(e)

proc filterFor*[A, B](w: World,
    pred: proc(e: Entity, a: var A, b: var B): bool {.closure.},
    idA, idB: uint32): seq[Entity] =
  result = newSeq[Entity]()
  for e in w.makeView(@[idA, idB], @[], nil):
    if hasFor[A](w, e, idA) and hasFor[B](w, e, idB) and
       pred(e, getFor[A](w, e, idA), getFor[B](w, e, idB)):
      result.add(e)

macro filter*(w: World, args: varargs[untyped]): untyped =
  ## filter(world, Health) do (e, h): bool   -- live, uncached.
  if args.len < 2:
    error("filter needs at least one component type and a predicate", args[0])
  let (types, rawBody) = collectTypes(args)
  let body = typedLambda(rawBody, types, true)
  let call = newTree(nnkBracketExpr, newIdentNode("filterFor"))
  for t in types:
    call.add(t)
  var callArgs = @[w, body]
  for t in types:
    callArgs.add(idCall(t))
  result = newCall(call, callArgs)