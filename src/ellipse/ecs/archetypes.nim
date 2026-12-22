## Entity classes (archetypes): named, cataloged blueprints built with
## a fluent EntityBuilder, plus world-bound Spawner interfaces.
##
## An archetype is an ordered list of erased component operations
## (add-with-value, add-default, remove, factory) captured closures.
## Spawning clones the op list, optionally runs spawn-time overrides
## on the clone, then spawns the entity and applies the ops in order --
## so `add` after `remove` re-adds, `set`/`add` of a present type
## replaces, remove of an absent type is a no-op. Zero registration
## still holds: component ids come from the typeId macro exactly as in
## ecs/core, and columns/ decoders are created lazily on first spawn.
##
## Every archetype spawn also records the class itself:
## `ArchetypeRef(name)` is applied first (removable like any other
## component via b.remove(ArchetypeRef)), and builder tags are applied
## as a `Tags(values)` component before the ops.

import std/[algorithm, macros, strutils, tables]
import ./core
import ./types

export types

type
  Tags* = object
    ## String tags attached by EntityBuilder.tag(...).
    values*: seq[string]

  ArchetypeRef* = object
    ## The catalog class an entity was spawned from.
    name*: string

  ComponentOp* = object
    ## One erased blueprint step (internal plumbing, kept public so
    ## Archetype values can be inspected/moved between catalogs).
    id*: uint32
    apply*: proc(w: World, e: Entity) {.closure.}
    touch*: proc(w: World) {.closure.}  ## ensure the typed column exists

  Archetype* = object
    name*: string
    ops*: seq[ComponentOp]
    tags*: seq[string]

  EntityBuilder* = ref object
    ops*: seq[ComponentOp]
    tags*: seq[string]

  ArchetypeCatalog* = ref object
    archetypes: Table[string, Archetype]
    order: seq[string]

  Spawner* = ref object
    ## A catalog+world spawn interface: spawner.spawn("enemy").
    catalog*: ArchetypeCatalog
    world*: World

proc newEntityBuilder*(): EntityBuilder =
  ## An empty blueprint, usable without any catalog.
  EntityBuilder(ops: newSeq[ComponentOp](), tags: newSeq[string]())

proc addOp*(b: EntityBuilder, id: uint32,
            op: proc(w: World, e: Entity) {.closure.},
            touch: proc(w: World) {.closure.} = nil) =
  ## Internal: append an erased operation (macro expansion target).
  b.ops.add(ComponentOp(id: id, apply: op, touch: touch))

proc tag*(b: EntityBuilder, value: string) =
  ## Attach a string tag (applied as Tags on spawn/apply).
  b.tags.add(value)

proc opCount*(b: EntityBuilder): int {.inline.} =
  b.ops.len

proc componentTypeIds*(b: EntityBuilder): seq[uint32] =
  ## Ids of all recorded ops, in application order (diagnostics).
  result = newSeqOfCap[uint32](b.ops.len)
  for op in b.ops:
    result.add(op.id)

proc apply*(b: EntityBuilder, w: World, e: Entity) =
  ## Apply this blueprint to an existing live entity: tags first,
  ## then ops in order (later ops win on conflicts).
  if not w.alive(e):
    failEcs("builder.apply: entity " & $e & " is not alive in this world")
  if b.tags.len > 0:
    discard addFor[Tags](w, e, Tags(values: b.tags), typeId(Tags))
  for op in b.ops:
    op.apply(w, e)

proc spawn*(b: EntityBuilder, w: World): Entity =
  ## Spawn a fresh entity from this blueprint.
  result = w.spawn()
  b.apply(w, result)

# ---------------------------------------------------------------------------
# Builder macros (typed values captured once; factories re-run per spawn)
# ---------------------------------------------------------------------------

proc builderAddExpansion(b: NimNode, value: NimNode, t: NimNode,
                         id: NimNode): NimNode =
  result = quote do:
    block:
      let capturedValue = `value`
      `b`.addOp(`id`, proc(w: World, e: Entity) {.closure.} =
          discard addFor[`t`](w, e, capturedValue, `id`),
        proc(w: World) {.closure.} =
          ensureComponentFor[`t`](w, `id`))

macro add*(b: EntityBuilder, value: typed): untyped =
  ## b.add(Position(x: 1, y: 2)): append an add/replace operation.
  ## The value is evaluated once, now; each spawn copies it in.
  let t = typeOfValue(value)
  result = builderAddExpansion(b, value, t, compileTypeId(t))

macro set*(b: EntityBuilder, value: typed): untyped =
  ## b.set(Health(hp: 99)): like add (replace semantics) -- named for
  ## overriding an inherited component at spawn time.
  let t = typeOfValue(value)
  result = builderAddExpansion(b, value, t, compileTypeId(t))

macro addDefault*(b: EntityBuilder, kind: typedesc): untyped =
  ## b.addDefault(Position): append add of default(Position).
  let id = compileTypeId(kind)
  let dflt = newCall(newIdentNode("default"), kind)
  result = builderAddExpansion(b, dflt, kind, id)

macro remove*(b: EntityBuilder, kind: typedesc): untyped =
  ## b.remove(Velocity): append a detach operation (no-op if absent).
  let id = compileTypeId(kind)
  let id2 = compileTypeId(kind)
  result = quote do:
    `b`.addOp(`id`, proc(w: World, e: Entity) {.closure.} =
        discard removeById(w, e, `id2`),
      proc(w: World) {.closure.} =
        ensureComponentFor[`kind`](w, `id2`))

macro addIf*(b: EntityBuilder, cond: typed, value: typed): untyped =
  ## b.addIf(isBoss, Health(hp: 99)): append add only when cond held at
  ## build time.
  let t = typeOfValue(value)
  let id = compileTypeId(t)
  result = quote do:
    block:
      let capturedCond = `cond`
      let capturedValue = `value`
      `b`.addOp(`id`, proc(w: World, e: Entity) {.closure.} =
          if capturedCond:
            discard addFor[`t`](w, e, capturedValue, `id`),
        proc(w: World) {.closure.} =
          ensureComponentFor[`t`](w, `id`))

proc factoryLambda(body: NimNode, kind: NimNode): NimNode =
  ## Rewrite a no-parameter do-block `do: expr` to proc(): Kind.
  ## A parameterless do-block arrives as a bare statement list;
  ## wrap it into a constructed lambda.
  if body.kind == nnkStmtList:
    let prag0 = newTree(nnkPragma)
    prag0.add(newIdentNode("closure"))
    let params0 = newTree(nnkFormalParams, freshType(kind))
    return newTree(nnkLambda, newEmptyNode(), newEmptyNode(),
                   newEmptyNode(), params0, prag0, newEmptyNode(), body)
  if body.kind notin {nnkDo, nnkLambda}:
    return body
  var params: NimNode
  for c in body:
    if c.kind == nnkFormalParams:
      params = c
      break
  if params.isNil:
    return body
  var names = 0
  for i in 1 ..< params.len:
    names += params[i].len - 2
  if names > 0:
    error("addFactory do-block takes no parameters: do: <expr>", body)
  params[0] = freshType(kind)
  let prag = newTree(nnkPragma)
  prag.add(newIdentNode("closure"))
  body[4] = prag
  result = body

macro addFactory*(b: EntityBuilder, kind: typedesc, body: untyped): untyped =
  ## b.addFactory(Position) do: Position(x: float(rand(10)))
  ## The factory runs fresh on every spawn/apply.
  let id = compileTypeId(kind)
  let f = factoryLambda(body, kind)
  result = quote do:
    block:
      let factory: proc(): `kind` {.closure.} = `f`
      `b`.addOp(`id`, proc(w: World, e: Entity) {.closure.} =
          discard addFor[`kind`](w, e, factory(), `id`),
        proc(w: World) {.closure.} =
          ensureComponentFor[`kind`](w, `id`))

proc builderLambda(body: NimNode, context: string): NimNode =
  ## Rewrite a do-block taking the builder: set its (single) parameter
  ## type to EntityBuilder so do-block inference is unnecessary. A
  ## parameterless do-block (`do: b.add(...)`) gains a `b` parameter.
  ## Plain proc values pass through untouched.
  if body.kind == nnkStmtList:
    let prag0 = newTree(nnkPragma)
    prag0.add(newIdentNode("closure"))
    let def = newTree(nnkIdentDefs, newIdentNode("b"),
                      newIdentNode("EntityBuilder"), newEmptyNode())
    let params0 = newTree(nnkFormalParams, newEmptyNode(), def)
    return newTree(nnkLambda, newEmptyNode(), newEmptyNode(),
                   newEmptyNode(), params0, prag0, newEmptyNode(), body)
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
  for i in 1 ..< params.len:
    let def = params[i]
    for j in 0 ..< def.len - 2:
      names.add($def[j])
  if names.len > 1:
    error(context & " do-block takes at most the builder parameter", body)
  let prag = newTree(nnkPragma)
  prag.add(newIdentNode("closure"))
  body[4] = prag
  let newParams = newTree(nnkFormalParams)
  newParams.add(params[0])
  let paramName = if names.len == 1: names[0] else: "b"
  newParams.add(newTree(nnkIdentDefs, newIdentNode(paramName),
                        newIdentNode("EntityBuilder"), newEmptyNode()))
  for i in 0 ..< body.len:
    if body[i].kind == nnkFormalParams:
      body[i] = newParams
      break
  result = body

# ---------------------------------------------------------------------------
# Catalog
# ---------------------------------------------------------------------------

proc newArchetypeCatalog*(): ArchetypeCatalog =
  ArchetypeCatalog(archetypes: initTable[string, Archetype](),
                   order: newSeq[string]())

proc defineFrom*(cat: ArchetypeCatalog, name: string,
                 build: proc(b: EntityBuilder) {.closure.}) =
  ## Internal (macro target): run build on a fresh builder (seeded with
  ## the ArchetypeRef op) and catalog the result under name, replacing
  ## any previous definition of the same name.
  let b = newEntityBuilder()
  let archetypeName = name
  b.addOp(typeId(ArchetypeRef), proc(w: World, e: Entity) {.closure.} =
      discard addFor[ArchetypeRef](w, e, ArchetypeRef(name: archetypeName),
                                   typeId(ArchetypeRef)),
    proc(w: World) {.closure.} =
      ensureComponentFor[ArchetypeRef](w, typeId(ArchetypeRef)))
  build(b)
  let archetype = Archetype(name: name, ops: b.ops, tags: b.tags)
  if name notin cat.archetypes:
    cat.order.add(name)
  cat.archetypes[name] = archetype

macro define*(cat: ArchetypeCatalog, name: string, body: untyped) =
  ## define(catalog, "enemy") do (b):
  ##   b.add(Position(x: 0, y: 0))
  ##   b.add(Health(hp: 30))
  ## Redefining a name replaces the previous blueprint.
  let typedBody = builderLambda(body, "define")
  result = quote do: `cat`.defineFrom(`name`, `typedBody`)

proc has*(cat: ArchetypeCatalog, name: string): bool {.inline.} =
  name in cat.archetypes

proc get*(cat: ArchetypeCatalog, name: string): Archetype =
  ## The cataloged blueprint, or EcsError listing available names.
  if name notin cat.archetypes:
    var available = cat.order
    available.sort()
    failEcs("archetype '" & name & "' is not cataloged (available: " &
            (if available.len == 0: "<none>" else: available.join(", ")) & ")")
  result = cat.archetypes[name]

proc remove*(cat: ArchetypeCatalog, name: string): bool =
  ## Drop a blueprint from the catalog (live entities unaffected).
  if name notin cat.archetypes:
    return false
  cat.archetypes.del(name)
  var i = 0
  while i < cat.order.len:
    if cat.order[i] == name:
      cat.order.delete(i)
    else:
      inc i
  result = true

proc clear*(cat: ArchetypeCatalog) =
  cat.archetypes.clear()
  cat.order.setLen(0)

proc names*(cat: ArchetypeCatalog): seq[string] =
  ## Cataloged archetype names, in definition order.
  result = cat.order

proc builder*(a: Archetype): EntityBuilder =
  ## A mutable clone of this blueprint (ops list copied; closures and
  ## captured values shared) ready for overrides or direct spawn.
  EntityBuilder(ops: a.ops, tags: a.tags)

proc builder*(cat: ArchetypeCatalog, name: string): EntityBuilder =
  cat.get(name).builder()

proc touchAll*(cat: ArchetypeCatalog, w: World) =
  ## Create the typed column (and decoder) for every component type
  ## used by any cataloged archetype, plus Tags/ArchetypeRef. Call
  ## before restoring a snapshot so archetype-driven components
  ## decode without per-type ensureComponent boilerplate (the ellipse
  ## Ecs plugin does this automatically on load).
  for archetypeName in cat.order:
    for op in cat.archetypes[archetypeName].ops:
      if not op.touch.isNil:
        op.touch(w)
  ensureComponentFor[Tags](w, typeId(Tags))
  ensureComponentFor[ArchetypeRef](w, typeId(ArchetypeRef))

proc spawn*(a: Archetype, w: World): Entity =
  ## Spawn a plain instance of this archetype.
  a.builder().spawn(w)

proc spawnWithOverrides(a: Archetype, w: World,
                        overrides: proc(b: EntityBuilder) {.closure.}): Entity =
  let b = a.builder()
  overrides(b)
  result = b.spawn(w)

proc spawnWithOverrides(cat: ArchetypeCatalog, w: World, name: string,
                        overrides: proc(b: EntityBuilder) {.closure.}): Entity =
  cat.get(name).spawnWithOverrides(w, overrides)

proc spawn*(cat: ArchetypeCatalog, w: World, name: string): Entity =
  ## Spawn a cataloged archetype by name (EcsError if unknown).
  cat.get(name).spawn(w)

macro spawn*(cat: ArchetypeCatalog, w: World, name: string,
             body: untyped): Entity =
  ## spawn(catalog, world, "enemy") do (b):
  ##   b.set(Health(hp: 99))   # spawn-time overrides on a clone
  let typedBody = builderLambda(body, "spawn overrides")
  result = quote do: `cat`.spawnWithOverrides(`w`, `name`, `typedBody`)

macro spawn*(a: Archetype, w: World, body: untyped): Entity =
  ## spawn(archetype, world) do (b): ...  (overrides on a clone)
  let typedBody = builderLambda(body, "spawn overrides")
  result = quote do: `a`.spawnWithOverrides(`w`, `typedBody`)

proc spawner*(cat: ArchetypeCatalog, w: World): Spawner =
  ## Bind catalog+world into a spawn interface: spawner.spawn("enemy").
  Spawner(catalog: cat, world: w)

proc spawn*(s: Spawner, name: string): Entity =
  s.catalog.spawn(s.world, name)

proc spawnWithOverrides(s: Spawner, name: string,
                        overrides: proc(b: EntityBuilder) {.closure.}): Entity =
  s.catalog.spawnWithOverrides(s.world, name, overrides)

macro spawn*(s: Spawner, name: string, body: untyped): Entity =
  ## spawner.spawn("enemy") do (b): b.set(Health(hp: 99))
  let typedBody = builderLambda(body, "spawn overrides")
  result = quote do: `s`.spawnWithOverrides(`name`, `typedBody`)

proc builder*(s: Spawner, name: string): EntityBuilder =
  s.catalog.builder(name)