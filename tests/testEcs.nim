import std/[algorithm, os, strutils, unittest]
import ellipse/appdata/applicationData
import ellipse/ecs
import ellipse/serialization/serialization
import ./ecsKeyOther as otherEcs

type
  Position = object
    x, y: float
  Velocity = object
    x, y: float
  Health = object
    hp: int
  Label = object
    text: string
  Inventory = object
    items: seq[string]
  Tag = object

var dirCounter: int
var createdDirs: seq[string]

proc uniqueAppId(): string =
  inc dirCounter
  "ellipse-ecs-tests-" & $getCurrentProcessId() & "-" & $dirCounter

proc track(managerApplicationId: string) =
  let dir = applicationDirectory(managerApplicationId)
  if dir notin createdDirs:
    createdDirs.add(dir)

proc cleanupDirs() =
  for dir in createdDirs:
    if dirExists(dir):
      removeDir(dir)
  createdDirs = @[]

suite "ecs entities and zero-registration components":
  test "spawn, add, get, has, remove with no registration anywhere":
    var w = newEcs()
    let e = w.spawnWith(Position(x: 1, y: 2))
    check w.alive(e)
    check w.entityCount == 1
    check w.has(e, Position)
    check not w.has(e, Velocity)
    discard w.add(e, Velocity(x: 3, y: 4))
    check w.get(e, Velocity).x == 3
    w.get(e, Position).x = 10
    check w.get(e, Position).x == 10
    check w.remove(e, Velocity)
    check not w.has(e, Velocity)
    check not w.remove(e, Velocity)
    check w.componentCount(Position) == 1
    check w.componentCount(Velocity) == 0

  test "add replaces in place, addDefault and tryGet copy-out work":
    var w = newEcs()
    let e = w.spawn()
    discard w.add(e, Health(hp: 5))
    discard w.add(e, Health(hp: 9))
    check w.get(e, Health).hp == 9
    check w.componentCount(Health) == 1
    discard w.addDefault(e, Velocity)
    check w.has(e, Velocity)
    var hp: Health
    check w.tryGet(e, Health, hp)
    check hp.hp == 9
    var lab: Label
    check not w.tryGet(e, Label, lab)

  test "get on missing or stale entity raises, has stays false":
    var w = newEcs()
    let e = w.spawnWith(Position(x: 1, y: 2))
    expect(EcsError):
      discard w.get(e, Velocity)
    check w.destroyEntity(e)
    check not w.alive(e)
    check not w.has(e, Position)
    expect(EcsError):
      discard w.get(e, Position)
    expect(EcsError):
      discard w.add(e, Velocity(x: 1, y: 1))

  test "destroyed slots recycle with a new generation":
    var w = newEcs()
    let a = w.spawn()
    let b = w.spawn()
    let slotA = entitySlot(a)
    check w.destroyEntity(a)
    check not w.destroyEntity(a)
    let c = w.spawn()
    check entitySlot(c) == slotA
    check c != a
    check entityGeneration(c) != entityGeneration(a)
    check w.alive(c)
    check not w.alive(a)
    check w.alive(b)
    check not w.alive(InvalidEntity)

  test "empty components and managed components work":
    var w = newEcs()
    let e = w.spawnWith(Tag())
    check w.has(e, Tag)
    check w.componentCount(Tag) == 1
    discard w.add(e, Inventory(items: @["sword", "shield"]))
    check w.get(e, Inventory).items == @["sword", "shield"]
    check w.remove(e, Inventory)
    check not w.has(e, Inventory)

  test "withComponent runs iff present":
    var w = newEcs()
    let e = w.spawnWith(Position(x: 1, y: 1))
    var ran = 0
    check w.withComponent(e, Position) do (ent, p):
      inc ran
      p.x = 42
    check ran == 1
    check w.get(e, Position).x == 42
    let ranVel = w.withComponent(e, Velocity) do (ent, v):
      inc ran
      v.x = 1
    check not ranVel
    check ran == 1

  test "componentKey is stable per type and distinct across types":
    check componentKey(Position) == componentKey(Position)
    check componentKey(Position) != componentKey(Velocity)
    check componentKey(Position) != componentKey(Health)
    # Same-named type from another module is a different component:
    # distinct key and distinct dense id, no registration anywhere.
    check componentKey(otherEcs.Position) != componentKey(Position)
    check denseId(otherEcs.Position) != denseId(Position)
    check denseId(Position) == denseId(Position)

suite "ecs views":
  test "views match required components and exclude others":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 0, y: 0))
    discard w.add(a, Velocity(x: 1, y: 0))
    let b = w.spawnWith(Position(x: 0, y: 0))
    let c = w.spawnWith(Velocity(x: 1, y: 0))
    let d = w.spawn()
    let pv = w.view(Position, Velocity)
    check pv.len == 1
    check a in pv.entities
    check b notin pv.entities
    check w.view(Position).len == 2
    check w.view().len == 4
    check c in w.view(Velocity).entities
    check d in w.view().entities
    let noDead = w.view(Position).exclude(Health)
    check noDead.len == 2
    discard w.add(b, Health(hp: 3))
    let aliveOnly = w.view(Position).exclude(Health)
    check aliveOnly.len == 1

  test "structural views are interned per ecs by signature":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 0, y: 0))
    discard w.add(a, Velocity(x: 1, y: 0))
    let v1 = w.view(Position, Velocity)
    let v2 = w.view(Position, Velocity)
    check v1.base == v2.base
    check v1.len == 1
    let r0 = v1.rebuilds
    check v2.len == 1
    check v1.rebuilds == r0
    check w.view(Position).base != v1.base
    let ext = w.view(Position).require(Velocity)
    check ext.base == v1.base
    check w.view(Position).base.required.len == 1
    let excl = w.view(Position).exclude(Health)
    check excl == w.view(Position).exclude(Health)
    check w.view(Position).base.excluded.len == 0
    let p1 = w.withPredicate(Position) do (e, p):
      p.x > -1.0'f32
    let p2 = w.withPredicate(Position) do (e, p):
      p.x > -1.0'f32
    check p1 != p2
    check p1.len == 1
    check w.view(Position).len == 1

  test "views invalidate automatically and precisely (rebuild counter)":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 0, y: 0))
    discard w.add(a, Velocity(x: 1, y: 1))
    let v = w.view(Position)
    check v.len == 1
    let r0 = v.rebuilds
    # Unrelated structural change: adding Velocity must not rebuild.
    let b = w.spawn()
    discard w.add(b, Velocity(x: 2, y: 2))
    check v.len == 1
    check v.rebuilds == r0
    # Relevant change: adding Position rebuilds on next access.
    discard w.add(b, Position(x: 5, y: 5))
    check v.len == 2
    check v.rebuilds == r0 + 1
    # Value writes do not rebuild structural views.
    w.get(a, Position).x = 99
    check v.len == 2
    check v.rebuilds == r0 + 1
    # Remove and destroy also invalidate.
    check w.remove(b, Position)
    check v.len == 1
    check w.destroyEntity(a)
    check v.len == 0

  test "typed iteration and forEach see the same matching set":
    var w = newEcs()
    var ids: seq[Entity]
    for i in 0 ..< 5:
      let e = w.spawnWith(Position(x: float(i), y: 0))
      if i mod 2 == 0:
        discard w.add(e, Velocity(x: 10, y: 0))
      ids.add(e)
    var seen: seq[Entity]
    for (e, p, v) in w.view(Position, Velocity):
      seen.add(e)
      p.x += v.x
    check seen.len == 3
    var seenWorld: seq[Entity]
    for (e, p, v) in w.view(Position, Velocity):
      seenWorld.add(e)
    check seenWorld == seen
    # A held view variable iterates the same way.
    let held = w.view(Position, Velocity)
    var seenHeld: seq[Entity]
    for (e, p, v) in held:
      seenHeld.add(e)
      discard p
      discard v
    check seenHeld == seen
    # require/exclude preserve the typed wrapper.
    let heldExcl = held.exclude(Health)
    check heldExcl.len == 3
    var seenExcl = 0
    for (e, p, v) in w.view(Position, Velocity).exclude(Health):
      inc seenExcl
      discard p
      discard v
    check seenExcl == 3
    check w.get(ids[0], Position).x == 10
    check w.get(ids[1], Position).x == 1
    var sum = 0.0
    w.forEach(Position, Velocity) do (e, p, v):
      sum += p.x + v.x
    check sum == (10.0 + 12.0 + 14.0) + 30.0
    var count = 0
    for e in w.view(Position).entities:
      inc count
      discard e
    check count == 5

  test "direct view iteration works at any arity (0, 1, 6 components)":
    var w = newEcs()
    let e = w.spawnWith(Position(x: 1))
    discard w.add(e, Velocity(x: 2))
    discard w.add(e, Health(hp: 3))
    discard w.add(e, Label(text: "x"))
    discard w.add(e, Inventory(items: @["a"]))
    discard w.addDefault(e, Tag)
    var seen = 0
    for (ent, p, v, h, lab, inv, tag) in
        w.view(Position, Velocity, Health, Label, Inventory, Tag):
      inc seen
      check ent == e
      check p.x == 1 and v.x == 2 and h.hp == 3 and lab.text == "x"
      check inv.items == @["a"]
      discard tag
    check seen == 1
    var allCount = 0
    for ent in w.view():
      inc allCount
      check ent == e
    check allCount == 1

suite "ecs predicates":
  test "cached predicate views: structural auto-invalidate, values need invalidate":
    var w = newEcs()
    let a = w.spawnWith(Health(hp: 10))
    let b = w.spawnWith(Health(hp: 1))
    let strong = w.withPredicate(Health) do (e, h):
      h.hp > 5
    check strong.len == 1
    check a in strong.entities
    let r0 = strong.rebuilds
    # Value flip: cached result is (documentedly) stale until invalidate.
    w.get(b, Health).hp = 50
    check strong.len == 1
    check strong.rebuilds == r0
    strong.invalidate()
    check strong.len == 2
    # Structural change invalidates automatically, no manual invalidate.
    let c = w.spawnWith(Health(hp: 100))
    check strong.len == 3
    check c in strong.entities
    check w.destroyEntity(c)
    check strong.len == 2

  test "live filter always reflects current values":
    var w = newEcs()
    let a = w.spawnWith(Health(hp: 10))
    let b = w.spawnWith(Health(hp: 1))
    w.get(b, Health).hp = 50
    let hits = w.filter(Health) do (e, h):
      h.hp > 5
    check hits.len == 2
    check a in hits
    check b in hits

  test "multi-component predicates":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 100, y: 0))
    discard w.add(a, Velocity(x: 1, y: 0))
    discard w.add(a, Health(hp: 10))
    let b = w.spawnWith(Position(x: 0, y: 0))
    discard w.add(b, Health(hp: 10))
    let q = w.withPredicate(Position, Health) do (e, p, h):
      p.x > 50 and h.hp > 5
    check q.len == 1
    check a in q.entities
    check b notin q.entities

suite "ecs memory reuse":
  test "buffers retain capacity across destroy-all; release frees":
    var w = newEcs()
    w.reserveComponents(Position, 128)
    check w.componentCapacity(Position) >= 128
    var ids: seq[Entity]
    for i in 0 ..< 10:
      ids.add(w.spawnWith(Position(x: float(i), y: 0)))
    for e in ids:
      check w.destroyEntity(e)
    check w.componentCount(Position) == 0
    check w.componentCapacity(Position) >= 128
    check w.release(Position)
    check w.componentCapacity(Position) == 0
    check w.view(Position).len == 0
    # Column recreates lazily with zero registration.
    let e = w.spawnWith(Position(x: 1, y: 1))
    check w.has(e, Position)

  test "clear destroys entities but keeps buffers":
    var w = newEcs()
    for i in 0 ..< 20:
      discard w.spawnWith(Health(hp: i))
    let capBefore = w.componentCapacity(Health)
    w.clear()
    check w.entityCount == 0
    check w.componentCount(Health) == 0
    check w.componentCapacity(Health) == capBefore
    check w.view(Health).len == 0

  test "large ecs stays correct":
    var w = newEcs()
    w.reserveEntities(4096)
    w.reserveComponents(Position, 4096)
    var expected = 0
    for i in 0 ..< 4000:
      let e = w.spawnWith(Position(x: float(i), y: 0))
      if i mod 3 == 0:
        discard w.add(e, Velocity(x: 1, y: 0))
        inc expected
    check w.entityCount == 4000
    check w.view(Position, Velocity).len == expected
    var sum = 0.0
    w.forEach(Position) do (e, p):
      sum += p.x
    check sum == float(3999 * 4000 div 2)

suite "ecs serialization":
  test "snapshot/restore round-trips ids, generations and managed values":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 1, y: 2))
    discard w.add(a, Label(text: "hero"))
    discard w.add(a, Inventory(items: @["sword"]))
    let b = w.spawnWith(Position(x: 3, y: 4))
    let dead = w.spawn()
    check w.destroyEntity(dead)
    let snap = w.snapshot()
    var names: seq[string]
    for c in snap.components:
      names.add(c.typeName)
    var sortedNames = names
    sortedNames.sort()
    check names == sortedNames
    var w2 = newEcs()
    w2.restoreComponents(snap, Position, Label, Inventory)
    check w2.alive(a)
    check w2.alive(b)
    check not w2.alive(dead)
    check w2.get(a, Position).y == 2
    check w2.get(a, Label).text == "hero"
    check w2.get(a, Inventory).items == @["sword"]
    check w2.get(b, Position).x == 3
    # Next spawn reuses the same slot with the same next generation.
    check w2.spawn() == w.spawn()

  test "restore into untouched ecs fails loudly, skipUnknown drops":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 1, y: 1))
    discard w.add(a, Health(hp: 7))
    let snap = w.snapshot()
    var fresh = newEcs()
    try:
      fresh.restore(snap)
      fail()
    except SerializationError as error:
      check error.kind == seUnregisteredSchema
    check fresh.entityCount == 0
    var skipping = newEcs()
    skipping.ensureComponent(Position)
    skipping.restore(snap, EcsRestoreOptions(skipUnknown: true))
    check skipping.has(a, Position)
    check not skipping.has(a, Health)

  test "corrupt payload restore is atomic (ecs unchanged)":
    var w = newEcs()
    let a = w.spawnWith(Position(x: 1, y: 1))
    discard w.add(a, Health(hp: 5))
    var snap = w.snapshot()
    # Corrupt the Health payload.
    for c in snap.components.mitems:
      if c.typeName.endsWith("Health"):
        if c.entries.len > 0:
          c.entries[0].payload.data = "garbage-not-a-value"
    expect(SerializationError):
      w.restore(snap)
    check w.alive(a)
    check w.get(a, Position).x == 1
    check w.get(a, Health).hp == 5
    check w.entityCount == 1

  test "bundle sections round-trip in NIF and BIF with version envelope":
    for format in [Nif, Bif]:
      var w = newEcs()
      let a = w.spawnWith(Position(x: 8, y: 9))
      discard w.add(a, Label(text: "boxed"))
      var bundle = SerializedBundle.init(format)
      w.saveToBundle(bundle)
      check bundle.hasSection("ecs")
      check bundle.sectionPayload("ecs").contains("VersionedEnvelope")
      var w2 = newEcs()
      w2.ensureComponent(Position)
      w2.ensureComponent(Label)
      discard w2.loadFromBundle(bundle)
      check w2.alive(a)
      check w2.get(a, Position).x == 8
      check w2.get(a, Label).text == "boxed"
      # Touch-then-load path also works on a fresh ecs.
      var w3 = newEcs()
      w3.ensureComponent(Position)
      w3.ensureComponent(Label)
      discard w3.loadFromBundle(bundle)
      check w3.get(a, Label).text == "boxed"

  test "manager sections persist across worlds and formats":
    for format in [Nif, Bif]:
      var data = ApplicationDataManager.init(uniqueAppId(), format)
      track(data.applicationId())
      var w = newEcs()
      let a = w.spawnWith(Position(x: 4, y: 5))
      discard w.add(a, Health(hp: 42))
      w.saveToManager(data)
      check data.hasSection("ecs")
      var w2 = newEcs()
      w2.ensureComponent(Position)
      w2.ensureComponent(Health)
      discard w2.loadFromManager(data)
      check w2.alive(a)
      check w2.get(a, Health).hp == 42
      # And through a fresh manager instance (new process analogue).
      var data2 = ApplicationDataManager.init(data.applicationId(), format)
      registerEcsSchema(data2.schemas())
      var w3 = newEcs()
      w3.restoreComponents(data2.loadSection("ecs", EcsSnapshot),
                           Position, Health)
      check w3.get(a, Position).y == 5
    cleanupDirs()

  test "empty ecs snapshot round-trips":
    var w = newEcs()
    let snap = w.snapshot()
    check snap.components.len == 0
    var w2 = newEcs()
    w2.restore(snap)
    check w2.entityCount == 0
    let e = w2.spawnWith(Position(x: 1, y: 1))
    check w2.has(e, Position)

  test "standalone snapshot encode/decode":
    var w = newEcs()
    let a = w.spawnWith(Health(hp: 3))
    let encoded = encodeSnapshot(w.snapshot())
    let decoded = decodeSnapshot(encoded, Nif)
    var w2 = newEcs()
    w2.restoreComponents(decoded, Health)
    check w2.get(a, Health).hp == 3