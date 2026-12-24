## Snapshots: the full serialization backend, hooked into the ellipse
## serialization framework.
##
## A snapshot is one EcsSnapshot DTO. It is stored through the normal
## ellipse paths -- SerializedBundle sections (versioned envelope,
## migrations included) or ApplicationDataManager sections on disk --
## by registering exactly one schema, for EcsSnapshot itself. Component
## types are never registered: each entry payload is the component
## value encoded with ellipse's typed codec (encodePayload), tagged
## with the format it was encoded in, and decoded on restore by the
## store that the receiving ecs created lazily for that type name.
##
## Restore is atomic: every payload is validated (decoded once,
## discarded) and every entity reference checked against the snapshot
## slot tables before anything in the ecs changes. A snapshot naming
## a component type this ecs has never touched fails loudly
## (SerializationErrorKind.UnregisteredSchema) instead of silently dropping data, unless
## EcsRestoreOptions.skipUnknown is set. Touch types first with
## ensureComponentImpl[T] (or the restoreComponents macro below).

import std/[algorithm, hashes, sets]
import std/macros
import nifkit
import ../serialization/errors
import ../serialization/serialization
import ../appdata/types as appTypes
import ../appdata/sections
import ./core
import ./types

export types

proc defaultRestoreOptions*(): EcsRestoreOptions =
  EcsRestoreOptions(skipUnknown: false)

proc registerEcsSchema*(registry: SchemaRegistry, section = "ecs") {.raises: [SerializationError].} =
  ## Register the (single) snapshot schema. Idempotent: safe to call on
  ## every save/load, in every session.
  if not hasSchema[EcsSnapshot](registry, section):
    discard registerSchema[EcsSnapshot](registry, section, EcsSnapshotVersion)

# ---------------------------------------------------------------------------
# Snapshot creation
# ---------------------------------------------------------------------------

proc snapshot*(w: Ecs, format = Nif,
               limits = defaultCodecLimits()): EcsSnapshot {.raises: [SerializationError].} =
  ## Freeze the ecs: slot tables plus, per component type, every
  ## (packed entity id, encoded value) pair in dense order. Component
  ## columns are emitted sorted by type name so equal worlds with equal
  ## histories produce byte-identical snapshots.
  result.format = int(format)
  result.nextIndex = w.nextIndex
  result.freeList = w.freeList
  result.generations = w.slotGen
  result.alive = newSeqOfCap[uint32](w.slotAlive.len)
  for flag in w.slotAlive:
    result.alive.add(uint32(flag))
  var stores: seq[ComponentStore]
  for store in w.stores:
    if not store.isNil:
      stores.add(store)
  stores.sort(proc(a, b: ComponentStore): int = cmp(a.typeName, b.typeName))
  for store in stores:
    var comp = EcsComponentSnapshot(typeName: store.typeName,
                                    schemaVersion: EcsComponentSchemaVersion,
                                    entries: newSeqOfCap[EcsComponentEntry](store.dense.len))
    for pos, slot in store.dense:
      let e = packEntity(slot, w.slotGen[int(slot)])
      comp.entries.add(EcsComponentEntry(
        entity: uint32(e),
        payload: initNifBytes(store.encodeAt(pos, format, limits))))
    result.components.add(comp)

proc encodeSnapshot*(snap: EcsSnapshot,
                     limits = defaultCodecLimits()): string {.raises: [SerializationError].} =
  ## Encode a snapshot standalone (unversioned) via the ellipse codec.
  ## Prefer bundle/manager sections, which add the version envelope.
  encodePayload(SerializationFormat(snap.format), limits, snap,
                "ecs snapshot")

proc decodeSnapshot*(source: string, format: SerializationFormat,
                     limits = defaultCodecLimits(),
                     options = defaultTypedCodecOptions()): EcsSnapshot {.raises: [SerializationError].} =
  decodePayload[EcsSnapshot](format, limits, options, source, EcsSnapshot,
                             "ecs snapshot")

# ---------------------------------------------------------------------------
# Restore
# ---------------------------------------------------------------------------

type
  RestorePlan = object
    store: ComponentStore
    comp: EcsComponentSnapshot

proc snapFail(kind: SerializationErrorKind, message: string,
              schemaType = "EcsSnapshot",
              storedVersion = 0) {.noreturn.} =
  let err = newSerializationError(kind, message)
  err.schemaType = schemaType
  err.storedVersion = storedVersion
  raise err

proc restore*(w: Ecs, snap: EcsSnapshot,
              options = defaultRestoreOptions(),
              limits = defaultCodecLimits(),
              codecOptions = defaultTypedCodecOptions()) {.raises: [SerializationError].} =
  ## Replace the ecs's contents with the snapshot, byte for byte at
  ## the id level: entity ids, generations and the free list round-trip
  ## exactly, so handles taken before the snapshot stay valid (and
  ## stale ones stay stale) after the restore.
  if snap.format notin {0, 1}:
    snapFail(SerializationErrorKind.FormatMismatch,
             "ecs snapshot has invalid payload format " & $snap.format)
  let format = SerializationFormat(snap.format)
  if snap.generations.len != snap.alive.len or
     int(snap.nextIndex) != snap.generations.len:
    snapFail(SerializationErrorKind.InvalidEnvelope,
             "ecs snapshot slot tables are inconsistent")
  let slotCount = snap.generations.len
  for i in 0 ..< slotCount:
    if snap.generations[i] > EntityGenMask or snap.alive[i] > 1:
      snapFail(SerializationErrorKind.InvalidEnvelope,
               "ecs snapshot slot " & $i & " is corrupt")
  var freeSeen = newSeq[bool](slotCount)
  for slot in snap.freeList:
    if int(slot) >= slotCount or snap.alive[int(slot)] != 0 or
       freeSeen[int(slot)]:
      snapFail(SerializationErrorKind.InvalidEnvelope,
               "ecs snapshot free list is corrupt at slot " & $slot)
    freeSeen[int(slot)] = true

  # Phase 1: resolve stores, validate every reference and payload.
  # Nothing in the ecs has changed yet if this fails.
  var plans: seq[RestorePlan]
  var seenTypes = initHashSet[string]()
  for comp in snap.components:
    if comp.typeName in seenTypes:
      snapFail(SerializationErrorKind.InvalidEnvelope,
               "ecs snapshot repeats component type '" & comp.typeName & "'",
               comp.typeName)
    seenTypes.incl(comp.typeName)
    if comp.schemaVersion != EcsComponentSchemaVersion:
      snapFail(SerializationErrorKind.UnsupportedVersion,
               "ecs component '" & comp.typeName & "' payload version " &
                 $comp.schemaVersion & " is not supported (current " &
                 $EcsComponentSchemaVersion & ")",
               comp.typeName, comp.schemaVersion)
    let id = findTypeId(comp.typeName)
    let store = if id == high(uint32): nil else: w.storeForId(id)
    if store.isNil:
      if options.skipUnknown:
        continue
      snapFail(SerializationErrorKind.UnregisteredSchema,
               "ecs snapshot component '" & comp.typeName &
                 "' has no store in this ecs; touch it first " &
                 "(ensureComponent(ecs, T) / restoreComponents) or set " &
                 "skipUnknown", comp.typeName)
    var seenEntities = initHashSet[uint32]()
    for entry in comp.entries:
      let e = Entity(entry.entity)
      let slot = entitySlot(e)
      if slot < 0 or slot >= slotCount or snap.alive[slot] != 1 or
         snap.generations[slot] != entityGeneration(e):
        snapFail(SerializationErrorKind.InvalidEnvelope,
                 "ecs snapshot component '" & comp.typeName &
                   "' references dead entity " & $entry.entity,
                 comp.typeName)
      if entry.entity in seenEntities:
        snapFail(SerializationErrorKind.InvalidEnvelope,
                 "ecs snapshot component '" & comp.typeName &
                   "' repeats entity " & $entry.entity, comp.typeName)
      seenEntities.incl(entry.entity)
      try:
        store.validatePayload(entry.payload.data, format, limits, codecOptions)
      except SerializationError as error:
        raise annotate(error, schemaType = comp.typeName)
    plans.add(RestorePlan(store: store, comp: comp))

  # Phase 2: install slot tables, then component columns.
  w.slotGen = snap.generations
  w.slotAlive = newSeqOfCap[uint8](slotCount)
  for flag in snap.alive:
    w.slotAlive.add(uint8(flag))
  w.alivePos = newSeq[int32](slotCount)
  w.aliveSlots = newSeqOfCap[uint32](slotCount)
  for slot in 0 ..< slotCount:
    if w.slotAlive[slot] != 0:
      w.alivePos[slot] = int32(w.aliveSlots.len + 1)
      w.aliveSlots.add(uint32(slot))
  w.nextIndex = snap.nextIndex
  w.freeList = snap.freeList
  for store in w.stores:
    if not store.isNil:
      clearStore(store)
  for plan in plans:
    let store = plan.store
    for entry in plan.comp.entries:
      let slot = uint32(entitySlot(Entity(entry.entity)))
      ensureSparse(store, slot)
      let pos = store.dense.len
      store.sparse[int(slot)] = int32(pos + 1)
      store.dense.add(slot)
      store.resizeValues(pos + 1)
      try:
        store.decodeAt(pos, entry.payload.data, format, limits, codecOptions)
      except SerializationError as error:
        raise annotate(error, schemaType = plan.comp.typeName)
  inc w.entityVersion
  inc w.storeEpoch

macro restoreComponents*(w: Ecs, snap: EcsSnapshot,
                         types: varargs[untyped]): untyped =
  ## restoreComponents(ecs, snap, Position, Velocity): touch each
  ## listed component type (creating its decoder), then restore. The
  ## type list is not registration -- it is simply naming the types
  ## this session's code already uses, so a fresh ecs can decode a
  ## snapshot written by an earlier session.
  result = newStmtList()
  for t in types:
    result.add(quote do: ensureComponent(`w`, `t`))
  result.add(quote do: restore(`w`, `snap`))

# ---------------------------------------------------------------------------
# Bundle / manager integration (versioned envelope via ellipse schema)
# ---------------------------------------------------------------------------

proc saveToBundle*(w: Ecs, bundle: var SerializedBundle,
                   section = "ecs") {.raises: [SerializationError].} =
  ## Store the snapshot as a versioned bundle section.
  registerEcsSchema(bundle.schemas(), section)
  bundle.add(section, w.snapshot(format = bundle.format(),
                                 limits = bundle.codecLimits()))

proc loadFromBundle*(w: Ecs, bundle: SerializedBundle, section = "ecs",
                     options = defaultRestoreOptions()): EcsSnapshot {.raises: [SerializationError].} =
  ## Load and restore a bundle section written by saveToBundle.
  registerEcsSchema(bundle.schemas(), section)
  result = bundle.get(section, EcsSnapshot)
  w.restore(result, options, limits = bundle.codecLimits(),
            codecOptions = bundle.codecOptions())

proc saveToManager*(w: Ecs, mgr: appTypes.ApplicationDataManager,
                    section = "ecs") {.raises: [SerializationError].} =
  ## Persist the snapshot as an application-data section file (atomic
  ## write via the manager), Readable in a later session.
  registerEcsSchema(mgr.schemas(), section)
  mgr.saveSection(section, w.snapshot(format = mgr.format(),
                                      limits = mgr.codecLimits()))

proc loadFromManager*(w: Ecs, mgr: appTypes.ApplicationDataManager,
                      section = "ecs",
                      options = defaultRestoreOptions()): EcsSnapshot {.raises: [SerializationError].} =
  registerEcsSchema(mgr.schemas(), section)
  result = mgr.loadSection(section, EcsSnapshot)
  w.restore(result, options, limits = mgr.codecLimits(),
            codecOptions = mgr.codecOptions())
