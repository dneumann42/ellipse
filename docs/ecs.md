# Ellipse ECS — design

Zero-registration entity/component system with dense component columns,
automatically invalidated cached views, predicate queries, and full
snapshots through the ellipse serialization framework (versioned
`SerializedBundle` sections and `ApplicationDataManager` files, in both
NIF and BIF).

Import path: `ellipse/ecs` (umbrella over `ecs/types`, `ecs/core`,
`ecs/views`, `ecs/serialization`).

## Quick tour

```nim
import ellipse/ecs

type
  Position = object
    x, y: float
  Velocity = object
    x, y: float
  Health = object
    hp: int

var ecs = newEcs()
let hero = ecs.spawnWith(Position(x: 1, y: 2))   # no registration, ever
discard ecs.add(hero, Velocity(x: 3, y: 0))
discard ecs.add(hero, Health(hp: 10))

ecs.get(hero, Position).x = 4                     # borrowed var Position
if ecs.has(hero, Velocity):
  ecs.get(hero, Velocity).x = 5

for (e, pos, vel) in ecs.view(Position, Velocity):
  pos.x += vel.x

ecs.forEach(Position, Health) do (e, pos, hp):
  hp.hp -= 1

let strong = ecs.withPredicate(Health) do (e, h):
  h.hp > 5
check strong.len == 1                               # cached, auto-invalidated

ecs.saveToManager(manager)                        # snapshot to disk
# ... later session ...
ecs2.ensureComponent(Position)                    # teach decoder (see below)
ecs2.ensureComponent(Health)
discard ecs2.loadFromManager(manager)             # ids round-trip exactly
```

## Entities are integers, nothing else

`Entity` is a `distinct uint32`: bits 0–19 are `slot + 1`, bits 20–31 are
the slot generation (12 bits). `InvalidEntity` is 0. There is no entity
object, no per-entity allocation:

- `spawn` pops a recycled slot from the free list (LIFO) or allocates a
  new slot; generations bump on recycle, so a stale handle is detectable
  in O(1) (`alive` checks slot + generation).
- `destroyEntity` swap-removes the entity from every column, frees the
  slot for reuse, and returns false for stale/invalid handles.
- Capacity is 1,048,575 slots; a slot retires permanently after 4096
  recycles (generation wrap) instead of resurrecting ancient handles.
- `entityCount` is the dense alive-slot list length.

Snapshots preserve packed ids, generations, the free list and
`nextIndex` exactly, so handles taken before a snapshot remain valid —
and stale handles remain stale — after a restore.

## Zero registration, deterministic component keys

There is no `registerComponent[T]()` anywhere, and no id registration
of any kind. The macro behind every typed operation (`add`, `get`,
`view`, ...) injects a (hash, key) pair produced by `componentKey`:

- The key is a deterministic compile-time string: the type's name,
  its definition site (`getImpl(kind).lineInfo`) and its normalized
  instantiation repr. Same-named types in different modules, and
  different generic instantiations, never collide; the same type
  always produces the same key in every module, process and build --
  no macrocache involved (under ic:nifmake, module-group processes
  have divergent macrocache snapshots, which is exactly the failure
  deterministic keys remove).
- At runtime the key is interned (`denseIdForKey`) to a dense
  process-local id indexing the stores seq. Ids are never written by
  user code and never appear in snapshots (which store type names).

- The public operations are macros (`get(ecs, e, Position)`,
  `add(ecs, e, value)`, `view(ecs, Position, Velocity)`, … — the
  same typedesc-as-argument shape as `bundle.get(section, T)`, because
  Nim method calls cannot carry generic brackets). They expand to
  typed `*For` implementations with the id as a literal, so the hot
  path is: load `stores[id]`, probe `sparse[slot]`. No hashing, no
  allocation, no raw pointers anywhere in the API — borrowed access is
  `var T`.
- Runtime, a name↔id registry is populated lazily when a column is
  created (`registerTypeId(name(T), id)`). It exists only so snapshots
  can name component types across sessions; snapshots store type
  **names**, never ids, so ids may differ between builds/sessions
  without breaking saves.

`add` infers the component type from the value (`add(w, e, value)` is a
macro over a `typed` parameter, so it can key the id from the value's
type). `addDefault(w, e, T)` attaches `default(T)`.

## Component columns: sparse sets over dense values

Each component type gets one `ComponentStore` column, created lazily:

- `sparse[slot] -> dense row + 1` (0 = absent) — O(1) membership/lookup.
- `dense[row] -> slot` and `values[row] -> T` in a contiguous
  `seq[T]` — systems iterate flat, cache-friendly memory (the classic
  dense/sparse-set ECS layout). Removal is swap-with-last-row: O(1),
  no holes, one row copy.
- `values` live in a per-type holder referenced through a common
  `HolderBase` ref; the store itself is type-erased (closures for
  encode/decode/destroy/move) for destroy-all, snapshot and restore
  loops. Typed hot paths (`add`/`get`/`remove`) operate on `seq[T]`
  directly.
- Buffers never shrink on removal (`setLen` truncation keeps capacity)
  and slots recycle, so steady-state spawn/destroy churn does not
  allocate. `reserveEntities` / `reserveComponents(w, T, n)` pre-grow
  them; `release(w, T)` frees a column entirely; `clear(w)` destroys
  all entities but keeps every buffer.
- Removing/destroying a component assigns `default(T)` (through the
  typed path) or the erased `destroyAt` closure, so managed fields
  (strings, seqs, refs) are released — nothing leaks per component.
  Dropping the last `Ecs` reference frees everything: stores never
  reference the ecs and views are the only referrers of it, so there
  are no cycles.

Borrowed `var T` results are valid until the next structural change to
that column (add/remove of the same type may grow/move the buffer).
Use them within the iteration that produced them, as in every ECS.

## Required API semantics

- `add(w, e, value)`: attach; replaces in place if present (dense
  order and views unaffected). Raises `EcsError` for dead entities.
- `get(w, e, T)`: borrowed `var T`; raises `EcsError` if dead/stale or
  absent. Prefer `has(w, e, T)` guards for optional components.
- `tryGet(w, e, T, outVal)`: copy-out `var`/value form, false if absent.
- `withComponent(w, e, T) do (ent, c)`: callback form, runs iff present.
- `has`, `remove` (swap-remove, bool), `spawnWith(value)`,
  `spawnWithDefault(w, T)`, `componentCount(w, T)`,
  `componentCapacity(w, T)`, `clearComponents(w, T)`, `release(w, T)`,
  `ensureComponent(w, T)` (touch only — see restore below).

Component types may be any serializable-by-nifkit type, including
empty `object`s and types with managed fields. Anonymous types (bare
tuples) cannot be interned at compile time; use a named type.

## Views: cached, automatically and precisely invalidated

`ecs.view(Position, Velocity)` returns a `View` caching matching
entity ids. Validation uses stamps — entity version, store epoch, and
the version of every store the view mentions (`required` and
`excluded`):

- Structural changes to mentioned components (add/remove/destroy of an
  entity carrying them, `release`, restore) invalidate automatically.
- Changes to unmentioned components do **not** rebuild the view
  (observable via `view.rebuilds`), and neither does a bare
  spawn/destroy for views that require components. The all-entities
  view (`view(ecs)`) tracks the entity version.
- Rebuild scans the **smallest** dense column among required types and
  probes the rest through sparse indexes: O(smallest column + matches),
  never O(all entities).
- Value writes through `var T` do not change membership, so structural
  views stay correct without rebuilds.

Iteration: `for e in view.entities` (the cached seq), or directly
`for (e, a, b) in ecs.view(A, B)` yielding `(entity, var A, var B)`
at any arity -- `view` returns a typed wrapper whose `items` iterator
builds the yield tuple for the exact component list, so there is no
`.typed` suffix and no repeated type list. `forEach` callbacks over a
ecs or a view also exist. Do not structurally mutate the ecs
during iteration; writing component values is fine.
`view(A).exclude(T)` / `view(A).require(T)` are chainable builders
that preserve the typed wrapper.
`view.rebuilds` is a diagnostic counter.

## Predicates: cached views and live filters

- `ecs.withPredicate(Types…) do (e, …): bool` — a cached view whose
  members additionally satisfy the predicate. Structural changes
  invalidate it automatically; **value** changes that could flip the
  predicate do not (existing borrowed vars make membership detection
  impossible), so call `view.invalidate()` after such writes. This
  trade-off is deliberate: steady-state predicate views cost O(1).
- `ecs.filter(Types…) do (e, …): bool` — always-live scan returning
  matching ids, O(smallest column) per call, no invalidation semantics
  to reason about. Use it when correctness-under-mutation matters more
  than caching.

Both take 1–3 component types (plus entity) with typed do-block
parameters (`(e, h)` / `(p)`); the macros rewrite untyped do-block
parameters to `(Entity, var T…)` automatically, and plain proc values
work too.

## Archetypes: entity classes

```nim
var catalog = newArchetypeCatalog()
catalog.define("enemy") do (b):
  b.add(Position(x: 0, y: 0))
  b.add(Health(hp: 30))
  b.tag("hostile")

let e = catalog.spawn(ecs, "enemy")           # plain spawn
let boss = catalog.spawn(ecs, "enemy") do (b): # spawn-time overrides
  b.set(Health(hp: 99))                          # replace inherited
  b.remove(Velocity)                             # detach inherited
  b.add(Label(text: "boss"))                     # add new
```

An archetype is an ordered list of erased component operations.
Spawning clones the list, runs optional overrides on the clone, then
applies ops in order (`add` after `remove` re-adds; `set` is `add` with
replace semantics; removing an absent type is a no-op). Overrides
never mutate the cataloged definition. Every spawn also applies
`ArchetypeRef(name)` first — query classes with a predicate view on
it — and builder `tag(...)`s as a `Tags(values)` component; both are
ordinary components (removable, serializable).

Builder operations (all captured at build time, copied per spawn):

- `b.add(value)` / `b.set(value)` — value evaluated once at build;
  later mutation of the source variable does not affect spawns.
- `b.addDefault(T)`, `b.remove(T)`, `b.addIf(cond, value)`.
- `b.addFactory(T) do: expr` — expr re-evaluated fresh per spawn.
- `b.tag("hostile")`.

Interfaces, from most to least bound:

- `catalog.spawn(ecs, name[, overrides])` and
  `archetype.spawn(ecs[, overrides])` (via `catalog.get(name)`).
- `let spawner = catalog.spawner(ecs)` then
  `spawner.spawn("enemy")` / `spawner.spawn("enemy") do (b): …`.
- `catalog.builder(name)` / `archetype.builder()` — a mutable clone
  you can tweak imperatively, then `builder.spawn(ecs)` or
  `builder.apply(ecs, existingEntity)`.
- `newEntityBuilder()` — ad-hoc blueprints with no catalog.

Catalog management: `define` (redefining a name replaces),
`has`, `get` (raises `EcsError` listing available names), `names`
(definition order), `remove`, `clear`. Definitions are code — they
are not serialized; spawned entities serialize as usual (including
`ArchetypeRef`/`Tags` when present).

## In ellipse applications (plugins)

Projects that `import ellipse/applications` get the ECS and archetype
catalog with no further imports or wiring:

- The ECS modules are re-exported (`Ecs`, `ArchetypeCatalog`,
  `Spawner`, builders, views, snapshot helpers, and `componentKey`), so component types, `define`, `spawn`,
  `view`, `get`, … are all available in plugin code immediately.
- `applicationStates` now includes `ecs: Ecs`,
  `catalog: ArchetypeCatalog` and `spawner: Spawner`, so plugin hooks
  can simply declare them as parameters (matched by name, like `ui`
  or `appData`):

  ```nim
  plugin App:
    proc load(app: var Application, catalog: var ArchetypeCatalog,
              spawner: var Spawner) =
      catalog.define("enemy") do (b):
        b.add(Position(x: 0, y: 0))
        b.add(Health(hp: 30))
      discard spawner.spawn("enemy")

    proc update(ecs: Ecs) =
      ecs.forEach(Position, Velocity) do (e, pos, vel):
        pos.x += vel.x

    proc buildUi(ui: var WidgetUi, root: var WidgetNode, ecs: Ecs) =
      root = ui.build:
        Label("entities: " & $ecs.entityCount)
  ```

- A built-in `Ecs` plugin owns the lifecycle: it initializes the
  states at order -200 (with `Profiles`/`AppData`), and — when
  `ApplicationConfig.ecsSection` is non-empty — restores the ECS
  snapshot from that appData section at load order 200 (after app
  `load` hooks have defined archetypes; `catalog.touchAll(ecs)`
  prepares decoders for every archetype component type), and saves
  the snapshot on `unload` (which also covers reload-request
  restarts). With `ecsSection = ""` (default) there is no automatic
  persistence and no behavior change for existing apps.

  ```nim
  startApplication(ApplicationConfig(applicationId: "mygame",
    title: "My Game", size: vec2(1280, 720), ecsSection: "ecs"))
  ```

  Contract for automatic persistence: every component type present in
  a snapshot must be reachable from a cataloged archetype (touched by
  `touchAll`) or `ensureComponent`d in a `load` hook ordered before
  200; otherwise restore fails loudly with `seUnregisteredSchema`
  instead of silently dropping data. Prefer static plugins for ECS
  state (dynamic-plugin parameters form a shared context struct);
  manual control is always available via `ecs.saveToManager` /
  `ecs.loadFromManager` in your own hooks.

- New Nim projects forged from the blank template ship a minimal ECS
  demo plugin (define + spawn in `load`, count in `buildUi`).

## Serialization: snapshots through the ellipse framework

A snapshot is a single `EcsSnapshot` DTO — the only type ever
registered with the ellipse schema registry, via
`registerEcsSchema(registry, section = "ecs")` (idempotent):

- `saveToBundle(ecs, bundle)` / `loadFromBundle(ecs, bundle)` —
  versioned-envelope bundle sections (`ecsSnapshotVersion = 1`;
  migrations plug into the normal registry when the DTO evolves).
- `saveToManager(ecs, manager)` / `loadFromManager(ecs, manager)` —
  atomic application-data section files, readable next session.
- `snapshot(ecs, format, limits)` / `restore(ecs, snap, options,
  limits, codecOptions)` — in-memory DTO; `encodeSnapshot` /
  `decodeSnapshot` for standalone payloads.

DTO contents: payload format tag, `nextIndex`, free list, per-slot
generations and alive flags, and per component type (sorted by type
name, so equal worlds snapshot byte-identically): the type name,
per-component `schemaVersion` (currently 1), and `(packed entity id,
payload)` entries in dense order. Each payload is the component value
encoded with ellipse's typed codec (`encodePayload`) in the snapshot's
format and stored as `NifBytes`, so BIF (binary) payloads survive
inside the DTO in both NIF and BIF bundles.

Restore is **atomic**: slot tables are validated (generation/alive
consistency, free-list integrity), every entity reference checked
against the snapshot, and every payload decoded once and discarded —
all before the ecs changes. A type this ecs has never touched has
no decoder, so restore fails with `seUnregisteredSchema` naming the
type instead of silently dropping data. Teach a fresh ecs the types
first — zero registration still, just naming the types this session
already uses:

```nim
ecs2.restoreComponents(snap, Position, Velocity)  # macro: ensure + restore
# or: ecs2.ensureComponent(Position); ecs2.restore(snap)
# or: restore(snap, EcsRestoreOptions(skipUnknown: true)) to drop unknowns
```

`loadFromBundle`/`loadFromManager` restore in place and return the
snapshot DTO. Codec limits/options come from the bundle/manager when
using those helpers. Restoring replaces the ecs exactly (ids,
generations, free list); columns not present in the snapshot are
cleared, buffers retained.

## Threading, limits, non-goals

- One ecs is single-threaded; do not share or mutate it concurrently
  (the macrocache is compile-time only). The runtime name registry is
  process-global by design (it is just the inverse of compile-time ids).
- Max 1,048,575 slots, 4096 generations per slot (retired after wrap).
- Iteration order is dense-column order (driver = smallest column for
  views) — deterministic for a given history, but not sorted by id and
  not stable across swap-removes. Sort `view.entities` copies if you
  need id order.
- Component types must be nifkit-serializable for snapshots
  (non-finite floats, cyclic refs etc. fail at encode exactly as they
  do elsewhere in ellipse). In-memory use does not require this.
- No archetypes, relations, change detection (dirty flags), or
  systems scheduler — views/predicates/forEach are the query layer.

## Files

- `src/ellipse/ecs/types.nim` — `Entity`, `Ecs`, `View`, snapshot DTOs.
- `src/ellipse/ecs/core.nim` — interning (macrocache `typeId`),
  entities, sparse-set columns, component ops + macros.
- `src/ellipse/ecs/views.nim` — cached views, predicates, filters.
- `src/ellipse/ecs/archetypes.nim` — entity classes: catalog, builder, spawner.
- `src/ellipse/ecs/serialization.nim` — snapshots, bundle/manager glue.
- `src/ellipse/ecs.nim` — umbrella.
- `tests/testEcs.nim` — `nimble ecsTest`.
- `tests/testEcsArchetypes.nim` — `nimble ecsArchetypeTest`.

## Example

`docs/examples/ecsExample.nim` — runnable end-to-end demo (build with
`nim c -r --path:src docs/examples/ecsExample.nim` from the repo root).