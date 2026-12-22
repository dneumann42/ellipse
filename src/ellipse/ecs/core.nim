## World, entities and component columns: the zero-registration core.
##
## "Zero registration" means there is no registerComponent call, ever.
## Component type ids are assigned at compile time by the typeId macro
## (std/macrocache, keyed by the type's defining module and definition
## site, so same-named types in different modules never collide) and
## the public operations are thin macros that inject that id into the
## typed *For implementations below. A world's stores are a plain seq
## indexed by id, so a hot-path lookup is one array load plus one
## sparse probe -- no hashing, no allocation, no pointers in the API
## (borrowed access is var T, never ptr T).
##
## Each column is a sparse set:
##   sparse[slot]  -> dense row + 1 (0 = absent), grows to max slot
##   dense[row]    -> slot
##   values[row]   -> T, in a contiguous seq[T] (cache-friendly scans)
## Removal is swap-with-last-row: O(1), one row copy, no holes. Buffers
## only ever shrink via setLen truncation of the logical length;
## capacity is retained for reuse until release drops the column.

import std/[macrocache, macros, strutils, tables]
import typetraits
import nifkit
import ../serialization/codec
import ./types

export types

# ---------------------------------------------------------------------------
# Compile-time type ids (macrocache) + runtime name registry.
# Ids live only inside this process: snapshots store type names, and
# restore maps names back through the registry populated on first use.
# ---------------------------------------------------------------------------

const
  ecsTypeIdTable = CacheTable"ellipseEcsTypeIds.v1"
  ecsTypeIdCounter = CacheCounter"ellipseEcsTypeIds.v1"

proc compileTypeId*(typeNode: NimNode): NimNode =
  ## Macrocache id literal for an already-resolved type node.
  var t = typeNode
  while t.kind == nnkBracketExpr and t[0].strVal.toLowerAscii == "typedesc":
    t = t[1]
  if t.kind notin {nnkSym, nnkBracketExpr}:
    error("typeId: expected a named type, got " & $t.kind, typeNode)
  var inst = t.getTypeInst
  while inst.kind == nnkBracketExpr and inst[0].strVal.toLowerAscii == "typedesc":
    inst = inst[1]
  let key = t.strVal & "@" &
            getImpl(t).lineInfo & "|" & inst.treeRepr
  if key in ecsTypeIdTable:
    result = ecsTypeIdTable[key]
  else:
    let id = ecsTypeIdCounter.value
    inc(ecsTypeIdCounter)
    result = newLit(uint32(id))
    ecsTypeIdTable[key] = result

macro typeId*(kind: typedesc): untyped =
  ## The compile-time id of a component type. Same type, same id, in
  ## every module (the macrocache is program-wide and survives
  ## incremental builds); different types never share an id.
  result = compileTypeId(kind)

var gTypeNames: seq[string]
var gTypeIds: Table[string, uint32]

proc registerTypeId(name: string, id: uint32) =
  if name in gTypeIds:
    if gTypeIds[name] != id:
      failEcs("ecs type id registration mismatch for " & name)
    return
  if int(id) < gTypeNames.len and gTypeNames[int(id)] != name and
     gTypeNames[int(id)].len > 0:
    failEcs("ecs type id registration mismatch at id " & $id)
  if int(id) >= gTypeNames.len:
    gTypeNames.setLen(int(id) + 1)
  gTypeNames[int(id)] = name
  gTypeIds[name] = id

proc findTypeId*(name: string): uint32 =
  ## Runtime id registered for a type name, or high(uint32) if none.
  result = gTypeIds.getOrDefault(name, high(uint32))

proc typeNameOf*(typeId: uint32): string =
  ## Name registered for an id, or "" if that id is not registered yet.
  if int(typeId) < gTypeNames.len: gTypeNames[int(typeId)] else: ""

# ---------------------------------------------------------------------------
# Per-type dense value holder, referenced through HolderBase.
# ---------------------------------------------------------------------------

type
  TypedStore[T] = ref object of HolderBase
    values: seq[T]

proc storeForId*(w: World, typeId: uint32): ComponentStore {.inline.} =
  if int(typeId) < w.stores.len: w.stores[int(typeId)] else: nil

proc ensureStoreFor[T](w: World, id: uint32): tuple[store: ComponentStore,
                                                    typed: TypedStore[T]] =
  if int(id) < w.stores.len and not w.stores[int(id)].isNil:
    let store = w.stores[int(id)]
    return (store, TypedStore[T](store.holder))
  registerTypeId(name(T), id)
  let holder = TypedStore[T](values: newSeq[T]())
  let store = ComponentStore(typeId: id, typeName: name(T),
                             elemSize: sizeof(T), holder: holder)
  store.encodeAt = proc(pos: int, format: SerializationFormat,
                        limits: CodecLimits): string {.closure.} =
    encodePayload[T](format, limits, holder.values[pos],
                     "ecs component " & name(T))
  store.decodeAt = proc(pos: int, payload: string,
                        format: SerializationFormat, limits: CodecLimits,
                        options: TypedCodecOptions) {.closure.} =
    holder.values[pos] = decodePayload[T](format, limits, options, payload,
                                          T, "ecs component " & name(T))
  store.validatePayload = proc(payload: string,
                               format: SerializationFormat,
                               limits: CodecLimits,
                               options: TypedCodecOptions) {.closure.} =
    discard decodePayload[T](format, limits, options, payload, T,
                             "ecs component " & name(T))
  store.destroyAt = proc(pos: int) {.closure.} =
    holder.values[pos] = default(T)
  store.moveRow = proc(dst, src: int) {.closure.} =
    holder.values[dst] = holder.values[src]
  store.resizeValues = proc(n: int) {.closure.} =
    holder.values.setLen(n)
  if int(id) >= w.stores.len:
    w.stores.setLen(int(id) + 1)
  w.stores[int(id)] = store
  inc w.storeEpoch
  result = (store, holder)

proc lookupStoreFor[T](w: World, id: uint32): tuple[store: ComponentStore,
                                                    typed: TypedStore[T]] {.inline.} =
  if int(id) < w.stores.len and not w.stores[int(id)].isNil:
    let store = w.stores[int(id)]
    result = (store, TypedStore[T](store.holder))

# ---------------------------------------------------------------------------
# Sparse-set primitives (typed fast path + erased path share semantics)
# ---------------------------------------------------------------------------

proc ensureSparse*(store: ComponentStore, slot: uint32) {.inline.} =
  if store.sparse.len <= int(slot):
    store.sparse.setLen(int(slot) + 1)

proc densePos*(store: ComponentStore, slot: int): int {.inline.} =
  ## Dense row for a slot, or -1 when the entity lacks the component.
  if slot < 0 or slot >= store.sparse.len: -1
  else: int(store.sparse[slot]) - 1

proc hasSlot*(store: ComponentStore, slot: uint32): bool {.inline.} =
  store.densePos(int(slot)) >= 0

proc erasedRemoveRow(store: ComponentStore, slot: uint32) =
  let pos = store.densePos(int(slot))
  if pos < 0:
    return
  let last = store.dense.len - 1
  let lastSlot = store.dense[last]
  store.destroyAt(pos)
  if pos != last:
    store.moveRow(pos, last)
    store.sparse[int(lastSlot)] = int32(pos + 1)
    store.dense[uint32(pos)] = lastSlot
  store.dense.setLen(last)
  store.resizeValues(last)
  store.sparse[int(slot)] = 0
  inc store.version

proc clearStore*(store: ComponentStore) =
  ## Destroy every value (releasing managed fields), keep all capacity.
  for pos in 0 ..< store.dense.len:
    store.destroyAt(pos)
  store.resizeValues(0)
  store.dense.setLen(0)
  for i in 0 ..< store.sparse.len:
    store.sparse[i] = 0
  inc store.version

# ---------------------------------------------------------------------------
# Entities
# ---------------------------------------------------------------------------

proc newWorld*(): World =
  ## An empty world. Dropping the last World reference (and any views of
  ## it) frees every column; there are no cycles to leak through.
  World(slotGen: newSeq[uint32](), slotAlive: newSeq[uint8](),
        aliveSlots: newSeq[uint32](), alivePos: newSeq[int32](),
        freeList: newSeq[uint32](), nextIndex: 0,
        stores: newSeq[ComponentStore]())

proc isAliveExact(w: World, e: Entity): bool {.inline.} =
  let slot = entitySlot(e)
  slot >= 0 and slot < int(w.nextIndex) and
    w.slotAlive[slot] != 0 and w.slotGen[slot] == entityGeneration(e)

proc alive*(w: World, e: Entity): bool {.inline.} =
  ## True iff e is a live handle (right slot, right generation). A stale
  ## handle whose slot was recycled reports false.
  w.isAliveExact(e)

proc isAlive*(w: World, e: Entity): bool {.inline.} = w.alive(e)

proc entityCount*(w: World): int {.inline.} =
  w.aliveSlots.len

proc entityCapacity*(w: World): int {.inline.} =
  ## Slot-table capacity currently allocated (reuse headroom).
  w.slotGen.capacity

proc spawn*(w: World): Entity =
  ## A fresh entity id. Recycled slots bump their generation, so an old
  ## handle to the same slot stays recognisably stale.
  var slot: uint32
  if w.freeList.len > 0:
    slot = w.freeList[^1]
    w.freeList.setLen(w.freeList.len - 1)
    let gen = (w.slotGen[int(slot)] + 1) and entityGenMask
    if gen == 0:
      # Generation wrapped after 4096 recycles of this slot: retire the
      # slot for good rather than resurrecting ancient handles.
      return w.spawn()
    w.slotGen[int(slot)] = gen
  else:
    if int(w.nextIndex) >= maxEntitySlots:
      failEcs("ecs world entity capacity exhausted (" &
              $maxEntitySlots & " slots)")
    slot = w.nextIndex
    inc w.nextIndex
    w.slotGen.add(1)
    w.slotAlive.add(0)
    w.alivePos.add(0)
  w.slotAlive[int(slot)] = 1
  w.alivePos[int(slot)] = int32(w.aliveSlots.len + 1)
  w.aliveSlots.add(slot)
  inc w.entityVersion
  result = packEntity(slot, w.slotGen[int(slot)])

proc checkedSlot(w: World, e: Entity, op: string): int {.inline.} =
  if not w.isAliveExact(e):
    failEcs(op & ": entity " & $e & " is not alive in this world")
  entitySlot(e)

proc destroyEntity*(w: World, e: Entity): bool =
  ## Remove every component of e, retire the handle, recycle the slot.
  ## Component buffers keep their capacity for the next tenant.
  ## Returns false (no-op) for stale/invalid handles.
  if not w.isAliveExact(e):
    return false
  let slot = uint32(entitySlot(e))
  for store in w.stores:
    if not store.isNil:
      erasedRemoveRow(store, slot)
  let pos = int(w.alivePos[int(slot)]) - 1
  let last = w.aliveSlots.len - 1
  let lastSlot = w.aliveSlots[last]
  w.aliveSlots[uint32(pos)] = lastSlot
  w.alivePos[int(lastSlot)] = int32(pos + 1)
  w.aliveSlots.setLen(last)
  w.alivePos[int(slot)] = 0
  w.slotAlive[int(slot)] = 0
  w.freeList.add(slot)
  inc w.entityVersion
  result = true

proc despawn*(w: World, e: Entity): bool {.inline.} =
  w.destroyEntity(e)

proc clear*(w: World) =
  ## Destroy every entity and component. Buffers retain capacity.
  var slots = w.aliveSlots
  for slot in slots:
    discard w.destroyEntity(packEntity(slot, w.slotGen[int(slot)]))

proc reserveEntities*(w: World, n: int) =
  ## Grow slot-table capacity by n without changing the logical size.
  if n <= 0:
    return
  let base = int(w.nextIndex)
  w.slotGen.setLen(base + n)
  w.slotAlive.setLen(base + n)
  w.alivePos.setLen(base + n)
  w.slotGen.setLen(base)
  w.slotAlive.setLen(base)
  w.alivePos.setLen(base)

# ---------------------------------------------------------------------------
# Typed component implementations (called by the macros below; the *For
# names are internal plumbing -- use the macro forms in the comments).
# ---------------------------------------------------------------------------

proc addFor*[T](w: World, e: Entity, value: T, id: uint32): var T =
  ## add(world, entity, value): attach value (creating the column on
  ## first use); replaces in place if already present. The returned
  ## var is borrowed until the next structural change to this column.
  let slot = w.checkedSlot(e, "add[" & name(T) & "]")
  let (store, typed) = ensureStoreFor[T](w, id)
  ensureSparse(store, uint32(slot))
  let cur = store.sparse[slot]
  if cur != 0:
    typed.values[int(cur) - 1] = value
    result = typed.values[int(cur) - 1]
  else:
    let pos = store.dense.len
    store.sparse[slot] = int32(pos + 1)
    store.dense.add(uint32(slot))
    typed.values.add(value)
    inc store.version
    result = typed.values[pos]

proc getFor*[T](w: World, e: Entity, id: uint32): var T =
  ## get(world, entity, T): borrowed var to e's T. Raises EcsError if
  ## e is dead/stale or lacks T -- test with has(...) first when the
  ## component is optional, or use withComponent/tryGet.
  if not w.isAliveExact(e):
    failEcs("get[" & name(T) & "]: entity " & $e & " is not alive")
  let (store, typed) = lookupStoreFor[T](w, id)
  if store.isNil:
    failEcs("get[" & name(T) & "]: entity has no such component")
  let pos = store.densePos(entitySlot(e))
  if pos < 0:
    failEcs("get[" & name(T) & "]: entity " & $e & " lacks the component")
  result = typed.values[pos]

proc tryGetFor*[T](w: World, e: Entity, id: uint32, outVal: var T): bool =
  ## tryGet(world, entity, T, outVal): copy e's T into outVal.
  if not w.isAliveExact(e):
    return false
  let (store, typed) = lookupStoreFor[T](w, id)
  if store.isNil:
    return false
  let pos = store.densePos(entitySlot(e))
  if pos < 0:
    return false
  outVal = typed.values[pos]
  result = true

proc hasFor*[T](w: World, e: Entity, id: uint32): bool {.inline.} =
  if not w.isAliveExact(e):
    return false
  let (store, _) = lookupStoreFor[T](w, id)
  if store.isNil:
    return false
  store.densePos(entitySlot(e)) >= 0

proc removeFor*[T](w: World, e: Entity, id: uint32): bool =
  ## remove(world, entity, T): detach (swap-remove). False if absent.
  if not w.isAliveExact(e):
    return false
  let (store, typed) = lookupStoreFor[T](w, id)
  if store.isNil:
    return false
  let slot = entitySlot(e)
  let pos = store.densePos(slot)
  if pos < 0:
    return false
  let last = store.dense.len - 1
  let lastSlot = store.dense[last]
  typed.values[pos] = default(T)
  if pos != last:
    typed.values[pos] = typed.values[last]
    store.sparse[int(lastSlot)] = int32(pos + 1)
    store.dense[uint32(pos)] = lastSlot
  store.dense.setLen(last)
  typed.values.setLen(last)
  store.sparse[slot] = 0
  inc store.version
  result = true

proc removeById*(w: World, e: Entity, id: uint32): bool =
  ## Erased remove by compile-time id (builder/archetype apply path).
  if not w.isAliveExact(e):
    return false
  let store = w.storeForId(id)
  if store.isNil:
    return false
  let slot = uint32(entitySlot(e))
  if not store.hasSlot(slot):
    return false
  erasedRemoveRow(store, slot)
  result = true

proc ensureComponentFor*[T](w: World, id: uint32) =
  ## ensureComponent(world, T): create T's column (decoder) if needed.
  discard ensureStoreFor[T](w, id)

proc spawnWithFor*[T](w: World, value: T, id: uint32): Entity =
  result = w.spawn()
  discard w.addFor(result, value, id)

proc spawnWithDefaultFor*[T](w: World, id: uint32): Entity =
  w.spawnWithFor(default(T), id)

proc componentCountFor*(w: World, id: uint32): int {.inline.} =
  let store = w.storeForId(id)
  if store.isNil: 0 else: store.dense.len

proc componentCapacityFor*[T](w: World, id: uint32): int {.inline.} =
  let (store, typed) = lookupStoreFor[T](w, id)
  if store.isNil: 0 else: typed.values.capacity

proc reserveComponentsFor*[T](w: World, id: uint32, n: int) =
  if n <= 0:
    return
  let (store, typed) = ensureStoreFor[T](w, id)
  let base = typed.values.len
  typed.values.setLen(base + n)
  typed.values.setLen(base)
  let dbase = store.dense.len
  store.dense.setLen(dbase + n)
  store.dense.setLen(dbase)

proc releaseFor*(w: World, id: uint32): bool =
  ## release(world, T): destroy all values, free the column entirely.
  let store = w.storeForId(id)
  if store.isNil:
    return false
  clearStore(store)
  w.stores[int(id)] = nil
  inc w.storeEpoch
  result = true

proc clearComponentsFor*(w: World, id: uint32): bool =
  ## clearComponents(world, T): destroy values, keep buffers.
  let store = w.storeForId(id)
  if store.isNil:
    return false
  clearStore(store)
  result = true

proc withComponentFor*[T](w: World, e: Entity, id: uint32,
    body: proc(e: Entity, c: var T) {.closure.}): bool =
  ## withComponent(world, entity, T) do (e, c): ... -- runs body with a
  ## borrowed var iff e (alive) has T. Returns whether it ran.
  if not w.isAliveExact(e):
    return false
  let (store, typed) = lookupStoreFor[T](w, id)
  if store.isNil:
    return false
  let pos = store.densePos(entitySlot(e))
  if pos < 0:
    return false
  body(e, typed.values[pos])
  result = true

# ---------------------------------------------------------------------------
# Macro plumbing: fresh type nodes + typed do-block lambdas (shared
# with ecs/views). Nim does not infer do-block parameter types against
# proc-typed generic parameters, so macros rewrite untyped parameters
# with concrete types (Entity, var T) before forwarding; already-typed
# parameters and plain proc values pass through untouched.
# ---------------------------------------------------------------------------

proc freshType*(t: NimNode): NimNode =
  case t.kind
  of nnkIdent, nnkSym:
    result = newIdentNode(t.strVal)
  of nnkDotExpr:
    result = newTree(nnkDotExpr, freshType(t[0]), freshType(t[1]))
  of nnkBracketExpr:
    result = newTree(nnkBracketExpr)
    for c in t:
      result.add(freshType(c))
  else:
    result = t

proc typedLambda*(body: NimNode, types: seq[NimNode],
                  wantBool: bool): NimNode =
  if body.kind notin {nnkDo, nnkLambda}:
    return body
  var params: NimNode
  for c in body:
    if c.kind == nnkFormalParams:
      params = c
      break
  if params.isNil:
    return body
  var names: seq[string]
  var userType: NimNode
  for i in 1 ..< params.len:
    let def = params[i]
    for j in 0 ..< def.len - 2:
      names.add($def[j])
    if def[^2].kind != nnkEmpty:
      userType = def[^2]
  let hasEntity = names.len == types.len + 1
  if names.len != types.len and not hasEntity:
    error("ecs do-block parameter count does not match the component " &
      "types (expected " & $(types.len + 1) & " including the entity, " &
      "or " & $types.len & ")", body)
  if wantBool:
    params[0] = newIdentNode("bool")
  let prag = newTree(nnkPragma)
  prag.add(newIdentNode("closure"))
  body[4] = prag
  let newParams = newTree(nnkFormalParams)
  newParams.add(params[0])
  if not hasEntity:
    newParams.add(newTree(nnkIdentDefs, newIdentNode("_entity"),
                          newIdentNode("Entity"), newEmptyNode()))
  for i, nm in names:
    var ty: NimNode
    if not userType.isNil:
      ty = freshType(userType)
    elif hasEntity and i == 0:
      ty = newIdentNode("Entity")
    else:
      let ti = if hasEntity: i - 1 else: i
      ty = newTree(nnkVarTy, freshType(types[ti]))
    newParams.add(newTree(nnkIdentDefs, newIdentNode(nm), ty,
                          newEmptyNode()))
  for i in 0 ..< body.len:
    if body[i].kind == nnkFormalParams:
      body[i] = newParams
      break
  result = body

proc idCall*(kind: NimNode): NimNode =
  newCall(newIdentNode("typeId"), kind)

proc bracketCall*(name: string, kind: NimNode,
                 args: varargs[NimNode]): NimNode =
  let call = newTree(nnkBracketExpr, newIdentNode(name))
  call.add(kind)
  result = newCall(call, args)

proc typeOfValue*(value: NimNode): NimNode =
  ## Type node of a `typed` macro argument (unwraps typedesc[...]).
  result = value.getTypeInst
  while result.kind == nnkBracketExpr and result[0].strVal.toLowerAscii == "typedesc":
    result = result[1]

# ---------------------------------------------------------------------------
# Public macro forms.
# ---------------------------------------------------------------------------

macro get*(w: World, e: Entity, kind: typedesc): untyped =
  ## get(world, entity, Position): borrowed var Position (raises if absent).
  result = bracketCall("getFor", kind, w, e, idCall(kind))

macro has*(w: World, e: Entity, kind: typedesc): untyped =
  ## has(world, entity, Position): bool.
  result = bracketCall("hasFor", kind, w, e, idCall(kind))

macro remove*(w: World, e: Entity, kind: typedesc): untyped =
  ## remove(world, entity, Position): bool (swap-remove detach).
  result = bracketCall("removeFor", kind, w, e, idCall(kind))

macro add*(w: World, e: Entity, value: typed): untyped =
  ## add(world, entity, Position(x: 1, y: 2)): attach (replace if present);
  ## returns a borrowed var Position.
  let t = typeOfValue(value)
  result = bracketCall("addFor", t, w, e, value, compileTypeId(t))

macro addDefault*(w: World, e: Entity, kind: typedesc): untyped =
  ## addDefault(world, entity, Position): attach a default Position.
  let dflt = newCall(newIdentNode("default"), kind)
  result = bracketCall("addFor", kind, w, e, dflt, idCall(kind))

macro tryGet*(w: World, e: Entity, kind: typedesc,
              outVal: untyped): untyped =
  ## tryGet(world, entity, Position, outVal): copy-out, false if absent.
  result = bracketCall("tryGetFor", kind, w, e, idCall(kind), outVal)

macro ensureComponent*(w: World, kind: typedesc): untyped =
  ## ensureComponent(world, Position): create Position's column/decoder.
  ## Normally unnecessary (every op lazily creates it); needed before
  ## restoring snapshots into a fresh world (see restoreComponents).
  result = bracketCall("ensureComponentFor", kind, w, idCall(kind))

macro spawnWith*(w: World, value: typed): untyped =
  ## spawnWith(world, Position(x: 1, y: 2)): spawn + add.
  let t = typeOfValue(value)
  result = bracketCall("spawnWithFor", t, w, value, compileTypeId(t))

macro spawnWithDefault*(w: World, kind: typedesc): untyped =
  ## spawnWithDefault(world, Position): spawn + add default Position.
  result = bracketCall("spawnWithDefaultFor", kind, w, idCall(kind))

macro componentCount*(w: World, kind: typedesc): untyped =
  ## componentCount(world, Position): live entities carrying Position.
  result = newCall(newIdentNode("componentCountFor"), w, idCall(kind))

macro componentCapacity*(w: World, kind: typedesc): untyped =
  ## componentCapacity(world, Position): dense buffer capacity.
  result = bracketCall("componentCapacityFor", kind, w, idCall(kind))

macro reserveComponents*(w: World, kind: typedesc, n: untyped): untyped =
  ## reserveComponents(world, Position, 1024): grow dense buffers.
  result = bracketCall("reserveComponentsFor", kind, w, idCall(kind), n)

macro release*(w: World, kind: typedesc): untyped =
  ## release(world, Position): destroy all values, free the column.
  result = newCall(newIdentNode("releaseFor"), w, idCall(kind))

macro clearComponents*(w: World, kind: typedesc): untyped =
  ## clearComponents(world, Position): destroy values, keep buffers.
  result = newCall(newIdentNode("clearComponentsFor"), w, idCall(kind))

macro withComponent*(w: World, e: Entity, kind: typedesc,
                     body: untyped): untyped =
  ## withComponent(world, entity, Position) do (ent, p): ...
  ## Runs the body with a borrowed var iff the entity has Position.
  let typed = typedLambda(body, @[kind], false)
  result = bracketCall("withComponentFor", kind, w, e, idCall(kind), typed)