## Core types for the Ellipse ECS (see docs/ecs.md for the design).
##
## An entity is nothing but a packed integer id. All component data lives
## in dense per-type columns owned by the ecs; there is no per-entity
## allocation and no user-side registration anywhere in this API.

import std/[hashes, tables]
import nifkit
import ../serialization/errors
import ../serialization/types as serTypes

export serTypes.SerializationFormat

type
  Entity* = distinct uint32
    ## Generational integer id: bits 0..19 hold (slot + 1), bits 20..31
    ## hold the slot generation. 0 is never a valid entity, so a default
    ## Entity is the invalid entity. The generation makes stale handles
    ## (whose slot has been recycled) detectable in O(1).

  EcsError* = object of CatchableError
    ## Raised on ECS misuse: adding a component to a dead entity,
    ## spawning past the slot capacity, and similar contract violations.

  HolderBase* = ref object of RootObj
    ## Base of the per-type dense value holders (ecs/core.nim). Referenced
    ## through this base so stores never need raw pointers.

  ComponentStore* = ref object
    ## Type-erased sparse-set column for one component type. The typed
    ## values themselves live in a per-type holder captured by the
    ## closures below (see ecs/core.nim); this object only carries the
    ## erased bookkeeping: a sparse index (slot -> dense row + 1, 0 =
    ## absent), the dense slot list, and a structural version that view
    ## invalidation compares against.
    denseId*: uint32
    typeName*: string
    elemSize*: int
    sparse*: seq[int32]
    dense*: seq[uint32]
    version*: uint64
    holder*: HolderBase
    encodeAt*: proc(pos: int, format: SerializationFormat,
                    limits: CodecLimits): string {.closure, raises: [SerializationError].}
    decodeAt*: proc(pos: int, payload: string, format: SerializationFormat,
                    limits: CodecLimits, options: TypedCodecOptions) {.closure, raises: [SerializationError].}
    validatePayload*: proc(payload: string, format: SerializationFormat,
                           limits: CodecLimits,
                           options: TypedCodecOptions) {.closure, raises: [SerializationError].}
    destroyAt*: proc(pos: int) {.closure, raises: [SerializationError].}
    moveRow*: proc(dst, src: int) {.closure, raises: [SerializationError].}
    resizeValues*: proc(n: int) {.closure, raises: [SerializationError].}

  Ecs* = ref object
    ## The entity/component universe. A plain ref object with no cycles
    ## back from its stores, so dropping the last reference frees every
    ## buffer (values are destroyed through their type destructor).
    slotGen*: seq[uint32]      ## generation per slot (12-bit values)
    slotAlive*: seq[uint8]     ## 1 iff the slot currently holds an entity
    aliveSlots*: seq[uint32]   ## dense list of live slots (spawn order)
    alivePos*: seq[int32]      ## slot -> row in aliveSlots (+1), 0 = dead
    freeList*: seq[uint32]     ## recyclable slots, LIFO
    nextIndex*: uint32         ## slots ever allocated (== slotGen.len)
    stores*: seq[ComponentStore] ## by global type id; nil holes allowed
    entityVersion*: uint64     ## bumped by spawn/destroy/restore/clear
    storeEpoch*: uint64        ## bumped when a component store appears
    views*: Table[string, View] ## interned structural views by signature
                                ## key; see views.makeView

  View* = ref object
    ## A cached query: entity ids matching required components, minus
    ## excluded components, optionally filtered by a predicate.
    ## The cached list is rebuilt automatically when the entity version,
    ## the store epoch, or any relevant component store version changes;
    ## unrelated component changes do not invalidate the view.
    ecs*: Ecs
    required*: seq[uint32]
    excluded*: seq[uint32]
    predicate*: proc(e: Entity, w: Ecs): bool {.closure.}
    cached*: seq[Entity]
    cachedEntityVersion*: uint64
    cachedStoreEpoch*: uint64
    cachedStoreVersions*: seq[uint64] ## aligned with required & excluded
    dirty*: bool                    ## set by invalidate()
    rebuilds*: int                  ## diagnostic: number of rebuilds

  EcsComponentEntry* = object
    entity*: uint32   ## packed entity id (same encoding as Entity)
    payload*: NifBytes ## component value encoded with the ellipse codec
                             ## (bytes, so BIF payloads survive inside the DTO)

  EcsComponentSnapshot* = object
    typeName*: string        ## typetraits.name(T) of the component type
    schemaVersion*: int      ## per-component payload schema version
    entries*: seq[EcsComponentEntry]

  EcsSnapshot* = object
    ## The serializable snapshot DTO. This is the one type registered
    ## with the ellipse schema registry (see registerEcsSchema); the
    ## component types inside it are never registered anywhere.
    format*: int             ## SerializationFormat ord (0=Nif, 1=Bif)
    nextIndex*: uint32
    freeList*: seq[uint32]
    generations*: seq[uint32]
    alive*: seq[uint32]      ## per-slot 0/1 flags
    components*: seq[EcsComponentSnapshot]

  EcsRestoreOptions* = object
    skipUnknown*: bool       ## drop snapshot components with no store
                             ## in this ecs instead of failing

const
  InvalidEntity* = Entity(0)
  EntityIndexBits* = 20
  EntityGenBits* = 12
  EntityIndexMask* = uint32((1 shl EntityIndexBits) - 1)
  EntityGenMask* = uint32((1 shl EntityGenBits) - 1)
  MaxEntitySlots* = int(EntityIndexMask) ## slot+1 must fit in 20 bits
  EcsSnapshotVersion* = 1
  EcsComponentSchemaVersion* = 1

func packEntity*(slot, generation: uint32): Entity {.inline.} =
  Entity(((generation and EntityGenMask) shl EntityIndexBits) or
    ((slot + 1) and EntityIndexMask))

func entitySlot*(e: Entity): int {.inline.} =
  ## Slot index, or -1 for the invalid entity.
  let raw = uint32(e) and EntityIndexMask
  result = if raw == 0: -1 else: int(raw) - 1

func entityGeneration*(e: Entity): uint32 {.inline.} =
  (uint32(e) shr EntityIndexBits) and EntityGenMask

func isValid*(e: Entity): bool {.inline.} =
  uint32(e) != 0

proc `==`*(a, b: Entity): bool {.inline.} =
  uint32(a) == uint32(b)

proc `<`*(a, b: Entity): bool {.inline.} =
  uint32(a) < uint32(b)

proc hash*(e: Entity): Hash {.inline.} =
  Hash(uint32(e))

proc `$`*(e: Entity): string {.inline.} =
  "Entity(" & $uint32(e) & ")"

proc newEcsError*(message: string): ref EcsError =
  result = newException(EcsError, message)

proc failEcs*(message: string) {.noreturn.} =
  raise newEcsError(message)
