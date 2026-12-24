## Ecs, entities and component columns: the zero-registration core.
##
## "Zero registration" means there is no registerComponent call, ever.
## Component identity is a deterministic compile-time key (the
## componentKey macro: type name + defining site + instantiation repr,
## so same-named types in different modules never collide), interned
## at runtime to a dense id; the public operations are thin macros
## that inject that dense id into the typed Impl implementations
## below. A ecs's stores are a plain seq indexed by dense id, so a
## hot-path lookup is one array load plus one sparse probe -- no
## hashing, no allocation, no pointers in the API
## (borrowed access is var T, never ptr T).
##
## Each column is a sparse set:
##   sparse[slot]  -> dense row + 1 (0 = absent), grows to max slot
##   dense[row]    -> slot
##   values[row]   -> T, in a contiguous seq[T] (cache-friendly scans)
## Removal is swap-with-last-row: O(1), one row copy, no holes. Buffers
## only ever shrink via setLen truncation of the logical length;
## capacity is retained for reuse until release drops the column.

import std/[macros, strutils, tables]
import typetraits
import nifkit
import ../serialization/codec
import ./types

export types

# ---------------------------------------------------------------------------
# Compile-time component keys + runtime dense ids.
#
# A component type's identity is a deterministic key string computed
# by componentKey from the resolved type node (name + defining site +
# instantiation repr): the same string in every module, process and
# build, with no cache and no registration. At runtime the key is
# interned to a dense process-local id (denseIdForKey) indexing the
# stores seq. Ids never appear in snapshots (which store type names)
# and are never written by user code: every public op takes the type
# itself and the macros inject (hash, key) -> dense id.
#
# This replaces macrocache-assigned ids: under ic:nifmake, module
# groups compile in separate processes with divergent macrocache
# snapshots, so one type could receive different ids in different
# modules and its columns silently split. Explicit stable-id
# registration papered over that; deterministic keys remove the
# failure mode entirely.
# ---------------------------------------------------------------------------

proc typeKeyOf(typeNode: NimNode): string =
  ## Deterministic identity key for an already-resolved type node.
  var t = typeNode
  while t.kind == nnkBracketExpr and t[0].strVal.toLowerAscii == "typedesc":
    t = t[1]
  if t.kind notin {nnkSym, nnkBracketExpr}:
    error("componentKey: expected a named type, got " & $t.kind, typeNode)
  var inst = t.getTypeInst
  while inst.kind == nnkBracketExpr and inst[0].strVal.toLowerAscii == "typedesc":
    inst = inst[1]
  result = t.strVal & "@" &
           getImpl(t).lineInfo & "|" & inst.treeRepr

proc componentKeyHash(key: string): uint32 =
  ## FNV-1a 32 over the key bytes. Only a fast-path bucket for
  ## denseIdForKey; equality is always verified against the full key.
  result = 0x811c9dc5'u32
  for c in key:
    result = (result xor uint32(c)) * 0x01000193'u32

var gKeyIds: Table[uint32, uint32]
var gKeys: seq[string]

proc denseIdForKey*(hash: uint32; key: string): uint32 =
  ## Intern a component key to its dense process-local id (allocated
  ## sequentially on first sight). Internal plumbing for the typed
  ## macros -- user code never sees ids.
  let hit = gKeyIds.getOrDefault(hash, high(uint32))
  if hit != high(uint32) and int(hit) < gKeys.len and
      gKeys[int(hit)] == key:
    return hit
  for i, k in gKeys:
    if k == key:
      return uint32(i)
  result = uint32(gKeys.len)
  gKeys.add(key)
  if hit == high(uint32):
    gKeyIds[hash] = result

macro componentKey*(kind: typedesc): untyped =
  ## The deterministic compile-time identity key of a component type.
  ## Same type, same key, in every module/process/build; distinct
  ## types (including same-named types in different modules and
  ## distinct generic instantiations) never share a key.
  result = newLit(typeKeyOf(kind))

macro denseId*(kind: typedesc): untyped =
  ## Internal: runtime dense id for a component type (macro target
  ## for erased builder ops). Not part of the typed API surface.
  let key = typeKeyOf(kind)
  result = newCall(newIdentNode("denseIdForKey"),
                   newLit(componentKeyHash(key)), newLit(key))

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

proc storeForId*(w: Ecs, typeId: uint32): ComponentStore {.inline.} =
  if int(typeId) < w.stores.len: w.stores[int(typeId)] else: nil

proc ensureStore[T](w: Ecs, id: uint32): tuple[store: ComponentStore,
                                                    typed: TypedStore[T]] =
  if int(id) < w.stores.len and not w.stores[int(id)].isNil:
    let store = w.stores[int(id)]
    return (store, TypedStore[T](store.holder))
  registerTypeId(name(T), id)
  let holder = TypedStore[T](values: newSeq[T]())
  let store = ComponentStore(denseId: id, typeName: name(T),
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

proc lookupStore[T](w: Ecs, id: uint32): tuple[store: ComponentStore,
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

proc newEcs*(): Ecs =
  ## An empty ecs. Dropping the last Ecs reference (and any views of
  ## it) frees every column; there are no cycles to leak through.
  Ecs(slotGen: newSeq[uint32](), slotAlive: newSeq[uint8](),
        aliveSlots: newSeq[uint32](), alivePos: newSeq[int32](),
        freeList: newSeq[uint32](), nextIndex: 0,
        stores: newSeq[ComponentStore]())

proc isAliveExact(w: Ecs, e: Entity): bool {.inline.} =
  let slot = entitySlot(e)
  slot >= 0 and slot < int(w.nextIndex) and
    w.slotAlive[slot] != 0 and w.slotGen[slot] == entityGeneration(e)

proc alive*(w: Ecs, e: Entity): bool {.inline.} =
  ## True iff e is a live handle (right slot, right generation). A stale
  ## handle whose slot was recycled reports false.
  w.isAliveExact(e)

proc isAlive*(w: Ecs, e: Entity): bool {.inline.} = w.alive(e)

proc entityCount*(w: Ecs): int {.inline.} =
  w.aliveSlots.len

proc entityCapacity*(w: Ecs): int {.inline.} =
  ## Slot-table capacity currently allocated (reuse headroom).
  w.slotGen.capacity

proc spawn*(w: Ecs): Entity =
  ## A fresh entity id. Recycled slots bump their generation, so an old
  ## handle to the same slot stays recognisably stale.
  var slot: uint32
  if w.freeList.len > 0:
    slot = w.freeList[^1]
    w.freeList.setLen(w.freeList.len - 1)
    let gen = (w.slotGen[int(slot)] + 1) and EntityGenMask
    if gen == 0:
      # Generation wrapped after 4096 recycles of this slot: retire the
      # slot for good rather than resurrecting ancient handles.
      return w.spawn()
    w.slotGen[int(slot)] = gen
  else:
    if int(w.nextIndex) >= MaxEntitySlots:
      failEcs("ecs ecs entity capacity exhausted (" &
              $MaxEntitySlots & " slots)")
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

proc checkedSlot(w: Ecs, e: Entity, op: string): int {.inline.} =
  if not w.isAliveExact(e):
    failEcs(op & ": entity " & $e & " is not alive in this ecs")
  entitySlot(e)

proc destroyEntity*(w: Ecs, e: Entity): bool =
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

proc despawn*(w: Ecs, e: Entity): bool {.inline.} =
  w.destroyEntity(e)

proc clear*(w: Ecs) =
  ## Destroy every entity and component. Buffers retain capacity.
  var slots = w.aliveSlots
  for slot in slots:
    discard w.destroyEntity(packEntity(slot, w.slotGen[int(slot)]))

proc reserveEntities*(w: Ecs, n: int) =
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
# Typed component implementations (called by the macros below; the *Impl
# names are internal plumbing -- use the macro forms in the comments).
# ---------------------------------------------------------------------------

proc addImpl*[T](w: Ecs, e: Entity, value: T, id: uint32): var T =
  ## add(ecs, entity, value): attach value (creating the column on
  ## first use); replaces in place if already present. The returned
  ## var is borrowed until the next structural change to this column.
  let slot = w.checkedSlot(e, "addImpl[" & name(T) & "]")
  let (store, typed) = ensureStore[T](w, id)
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

proc getImpl*[T](w: Ecs, e: Entity, id: uint32): var T =
  ## get(ecs, entity, T): borrowed var to e's T. Raises EcsError if
  ## e is dead/stale or lacks T -- test with has(...) first when the
  ## component is optional, or use withComponent/tryGet.
  if not w.isAliveExact(e):
    failEcs("getImpl[" & name(T) & "]: entity " & $e & " is not alive")
  let (store, typed) = lookupStore[T](w, id)
  if store.isNil:
    failEcs("getImpl[" & name(T) & "]: entity has no such component")
  let pos = store.densePos(entitySlot(e))
  if pos < 0:
    failEcs("getImpl[" & name(T) & "]: entity " & $e & " lacks the component")
  result = typed.values[pos]

proc tryGetImpl*[T](w: Ecs, e: Entity, id: uint32, outVal: var T): bool =
  ## tryGet(ecs, entity, T, outVal): copy e's T into outVal.
  if not w.isAliveExact(e):
    return false
  let (store, typed) = lookupStore[T](w, id)
  if store.isNil:
    return false
  let pos = store.densePos(entitySlot(e))
  if pos < 0:
    return false
  outVal = typed.values[pos]
  result = true

proc hasImpl*[T](w: Ecs, e: Entity, id: uint32): bool {.inline.} =
  if not w.isAliveExact(e):
    return false
  let (store, _) = lookupStore[T](w, id)
  if store.isNil:
    return false
  store.densePos(entitySlot(e)) >= 0

proc removeImpl*(w: Ecs, e: Entity, id: uint32): bool =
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

proc ensureComponentImpl*[T](w: Ecs, id: uint32) =
  ## ensureComponent(ecs, T): create T's column (decoder) if needed.
  discard ensureStore[T](w, id)

proc spawnWithImpl*[T](w: Ecs, value: T, id: uint32): Entity =
  result = w.spawn()
  discard w.addImpl(result, value, id)

proc spawnWithDefaultImpl*[T](w: Ecs, id: uint32): Entity =
  w.spawnWithImpl(default(T), id)

proc componentCount*(w: Ecs, id: uint32): int {.inline.} =
  let store = w.storeForId(id)
  if store.isNil: 0 else: store.dense.len

proc componentCapacityImpl*[T](w: Ecs, id: uint32): int {.inline.} =
  let (store, typed) = lookupStore[T](w, id)
  if store.isNil: 0 else: typed.values.capacity

proc reserveComponentsImpl*[T](w: Ecs, id: uint32, n: int) =
  if n <= 0:
    return
  let (store, typed) = ensureStore[T](w, id)
  let base = typed.values.len
  typed.values.setLen(base + n)
  typed.values.setLen(base)
  let dbase = store.dense.len
  store.dense.setLen(dbase + n)
  store.dense.setLen(dbase)

proc release*(w: Ecs, id: uint32): bool =
  ## release(ecs, T): destroy all values, free the column entirely.
  let store = w.storeForId(id)
  if store.isNil:
    return false
  clearStore(store)
  w.stores[int(id)] = nil
  inc w.storeEpoch
  result = true

proc clearComponents*(w: Ecs, id: uint32): bool =
  ## clearComponents(ecs, T): destroy values, keep buffers.
  let store = w.storeForId(id)
  if store.isNil:
    return false
  clearStore(store)
  result = true

proc withComponentImpl*[T](w: Ecs, e: Entity, id: uint32,
    body: proc(e: Entity, c: var T) {.closure.}): bool =
  ## withComponent(ecs, entity, T) do (e, c): ... -- runs body with a
  ## borrowed var iff e (alive) has T. Returns whether it ran.
  if not w.isAliveExact(e):
    return false
  let (store, typed) = lookupStore[T](w, id)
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
  ## Dense-id expression for a component type. Resolved type nodes
  ## (syms from typedesc params / getTypeInst) are keyed right here
  ## into a denseIdForKey(hash, key) call; syntactic kinds (idents /
  ## dot-exprs from varargs[untyped] callers like view/forEach) are
  ## emitted as a denseId macro call, which resolves them in the
  ## caller's context (re-emitting a getTypeInst sym as a typedesc
  ## macro argument does not type-check).
  if kind.kind in {nnkSym, nnkBracketExpr}:
    let key = typeKeyOf(kind)
    result = newCall(newIdentNode("denseIdForKey"),
                     newLit(componentKeyHash(key)), newLit(key))
  else:
    result = newCall(newIdentNode("denseId"), kind)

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
# ---------------------------------------------------------------------------
# Public macro forms.
# ---------------------------------------------------------------------------

macro get*(w: Ecs, e: Entity, kind: typedesc): untyped =
  ## get(ecs, entity, Position): borrowed var Position (raises if absent).
  result = bracketCall("getImpl", kind, w, e, idCall(kind))

macro has*(w: Ecs, e: Entity, kind: typedesc): untyped =
  ## has(ecs, entity, Position): bool.
  result = bracketCall("hasImpl", kind, w, e, idCall(kind))

macro remove*(w: Ecs, e: Entity, kind: typedesc): untyped =
  ## remove(ecs, entity, Position): bool (swap-remove detach).
  result = newCall(newIdentNode("removeImpl"), w, e, idCall(kind))

macro add*(w: Ecs, e: Entity, value: typed): untyped =
  ## add(ecs, entity, Position(x: 1, y: 2)): attach (replace if present);
  ## returns a borrowed var Position.
  let t = typeOfValue(value)
  result = bracketCall("addImpl", t, w, e, value, idCall(t))

macro addDefault*(w: Ecs, e: Entity, kind: typedesc): untyped =
  ## addDefault(ecs, entity, Position): attach a default Position.
  let dflt = newCall(newIdentNode("default"), kind)
  result = bracketCall("addImpl", kind, w, e, dflt, idCall(kind))

macro tryGet*(w: Ecs, e: Entity, kind: typedesc,
              outVal: untyped): untyped =
  ## tryGet(ecs, entity, Position, outVal): copy-out, false if absent.
  result = bracketCall("tryGetImpl", kind, w, e, idCall(kind), outVal)

macro ensureComponent*(w: Ecs, kind: typedesc): untyped =
  ## ensureComponent(ecs, Position): create Position's column/decoder.
  ## Normally unnecessary (every op lazily creates it); needed before
  ## restoring snapshots into a fresh ecs (see restoreComponents).
  result = bracketCall("ensureComponentImpl", kind, w, idCall(kind))

macro spawnWith*(w: Ecs, value: typed): untyped =
  ## spawnWith(ecs, Position(x: 1, y: 2)): spawn + add.
  let t = typeOfValue(value)
  result = bracketCall("spawnWithImpl", t, w, value, idCall(t))

macro spawnWithDefault*(w: Ecs, kind: typedesc): untyped =
  ## spawnWithDefault(ecs, Position): spawn + add default Position.
  result = bracketCall("spawnWithDefaultImpl", kind, w, idCall(kind))

macro componentCount*(w: Ecs, kind: typedesc): untyped =
  ## componentCount(ecs, Position): live entities carrying Position.
  result = newCall(newIdentNode("componentCount"), w, idCall(kind))

macro componentCapacity*(w: Ecs, kind: typedesc): untyped =
  ## componentCapacity(ecs, Position): dense buffer capacity.
  result = bracketCall("componentCapacityImpl", kind, w, idCall(kind))

macro reserveComponents*(w: Ecs, kind: typedesc, n: untyped): untyped =
  ## reserveComponents(ecs, Position, 1024): grow dense buffers.
  result = bracketCall("reserveComponentsImpl", kind, w, idCall(kind), n)

macro release*(w: Ecs, kind: typedesc): untyped =
  ## release(ecs, Position): destroy all values, free the column.
  result = newCall(newIdentNode("release"), w, idCall(kind))

macro clearComponents*(w: Ecs, kind: typedesc): untyped =
  ## clearComponents(ecs, Position): destroy values, keep buffers.
  result = newCall(newIdentNode("clearComponents"), w, idCall(kind))

macro withComponent*(w: Ecs, e: Entity, kind: typedesc,
                     body: untyped): untyped =
  ## withComponent(ecs, entity, Position) do (ent, p): ...
  ## Runs the body with a borrowed var iff the entity has Position.
  ## (Macro, not a generic proc: typedLambda must inject the do-block
  ## parameter types, which expected-type propagation does not.)
  let typed = typedLambda(body, @[kind], false)
  result = bracketCall("withComponentImpl", kind, w, e, idCall(kind), typed)
