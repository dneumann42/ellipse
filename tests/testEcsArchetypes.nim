import std/[strutils, unittest]
import ellipse/ecs

type
  Position = object
    x, y: float
  Velocity = object
    x, y: float
  Health = object
    hp: int
  Label = object
    text: string

var factoryCounter: int

proc nextFactoryPos(): Position =
  inc factoryCounter
  result = Position(x: float(factoryCounter), y: 0)

proc buildSoldier(b: EntityBuilder) =
  b.add(Position(x: 0, y: 0))
  b.add(Health(hp: 50))

suite "ecs archetypes":
  test "define and spawn a cataloged class with defaults":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    cat.define("enemy") do (b):
      b.add(Position(x: 0, y: 0))
      b.add(Velocity(x: 1, y: 0))
      b.add(Health(hp: 30))
      b.tag("hostile")
      b.tag("ground")
    check cat.has("enemy")
    check cat.names == @["enemy"]
    let e = cat.spawn(w, "enemy")
    check w.alive(e)
    check w.get(e, Health).hp == 30
    check w.get(e, Velocity).x == 1
    check w.get(e, ArchetypeRef).name == "enemy"
    check w.get(e, Tags).values == @["hostile", "ground"]
    let e2 = cat.spawn(w, "enemy")
    check e2 != e
    check w.get(e2, Health).hp == 30

  test "spawn-time overrides: set, add, remove, add-after-remove":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    cat.define("enemy") do (b):
      b.add(Position(x: 0, y: 0))
      b.add(Velocity(x: 1, y: 0))
      b.add(Health(hp: 30))
    let boss = cat.spawn(w, "enemy") do (b):
      b.set(Health(hp: 99))
      b.remove(Velocity)
      b.add(Label(text: "boss"))
    check w.get(boss, Health).hp == 99
    check not w.has(boss, Velocity)
    check w.get(boss, Label).text == "boss"
    check w.get(boss, ArchetypeRef).name == "enemy"
    # Overrides do not mutate the catalog definition.
    let plain = cat.spawn(w, "enemy")
    check w.get(plain, Health).hp == 30
    check w.has(plain, Velocity)
    check not w.has(plain, Label)
    # Remove then re-add in the same override wins last.
    let swift = cat.spawn(w, "enemy") do (b):
      b.remove(Velocity)
      b.add(Velocity(x: 7, y: 0))
      b.remove(Label)
    check w.get(swift, Velocity).x == 7

  test "remove ArchetypeRef and addIf conditionals":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    var bossFight = true
    cat.define("enemy") do (b):
      b.add(Health(hp: 10))
      b.addIf(bossFight, Label(text: "boss"))
    let faint = spawn(cat.get("enemy"), w) do (b):
      b.remove(ArchetypeRef)
    check not w.has(faint, ArchetypeRef)
    check w.get(faint, Label).text == "boss"
    bossFight = false
    cat.define("enemy") do (b):
      b.remove(ArchetypeRef)
      b.add(Health(hp: 10))
      b.addIf(bossFight, Label(text: "boss"))
    let calm = cat.spawn(w, "enemy")
    check not w.has(calm, ArchetypeRef)
    check not w.has(calm, Label)

  test "values are captured at build time, factories run per spawn":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    var baseHp = 10
    cat.define("dummy") do (b):
      b.add(Health(hp: baseHp))
    baseHp = 777
    let a = cat.spawn(w, "dummy")
    check w.get(a, Health).hp == 10
    cat.define("spawner") do (b):
      b.addFactory(Position) do:
        nextFactoryPos()
    factoryCounter = 0
    let p1 = cat.spawn(w, "spawner")
    let p2 = cat.spawn(w, "spawner")
    check w.get(p1, Position).x == 1
    check w.get(p2, Position).x == 2

  test "standalone builder, apply to existing entity, catalog builder":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    cat.define("soldier", buildSoldier)
    let b = cat.builder("soldier")
    b.set(Health(hp: 80))
    b.addDefault(Velocity)
    let e = b.spawn(w)
    check w.get(e, Health).hp == 80
    check w.has(e, Velocity)
    let plain = cat.spawn(w, "soldier")
    check w.get(plain, Health).hp == 50
    # Apply an ad-hoc blueprint to an existing bare entity.
    let bare = w.spawn()
    let adhoc = newEntityBuilder()
    adhoc.add(Label(text: "marked"))
    adhoc.tag("quest")
    adhoc.apply(w, bare)
    check w.get(bare, Label).text == "marked"
    check w.get(bare, Tags).values == @["quest"]
    expect(EcsError):
      adhoc.apply(w, InvalidEntity)

  test "spawner interface binds catalog and world":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    cat.define("enemy") do (b):
      b.add(Health(hp: 30))
    let spawner = cat.spawner(w)
    let a = spawner.spawn("enemy")
    let chief = spawner.spawn("enemy") do (b):
      b.set(Health(hp: 300))
    check w.get(a, Health).hp == 30
    check w.get(chief, Health).hp == 300
    check spawner.builder("enemy").opCount >= 2

  test "catalog management: unknown names, redefine, remove, clear":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    expect(EcsError):
      discard cat.get("ghost")
    expect(EcsError):
      discard cat.spawn(w, "ghost")
    try:
      discard cat.get("ghost")
      fail()
    except EcsError as error:
      check error.msg.contains("ghost")
    cat.define("enemy") do (b):
      b.add(Health(hp: 1))
    cat.define("npc") do (b):
      b.add(Health(hp: 2))
    check cat.names == @["enemy", "npc"]
    cat.define("enemy") do (b):
      b.add(Health(hp: 111))
    check w.get(cat.spawn(w, "enemy"), Health).hp == 111
    check cat.remove("enemy")
    check not cat.has("enemy")
    check not cat.remove("enemy")
    cat.clear()
    check cat.names.len == 0

  test "archetypes integrate with views and serialization":
    var w = newWorld()
    var cat = newArchetypeCatalog()
    cat.define("enemy") do (b):
      b.add(Health(hp: 30))
      b.tag("hostile")
    cat.define("npc") do (b):
      b.add(Health(hp: 5))
    discard cat.spawn(w, "enemy")
    discard cat.spawn(w, "enemy")
    discard cat.spawn(w, "npc")
    let foes = w.withPredicate(ArchetypeRef) do (e, r):
      r.name == "enemy"
    check foes.len == 2
    let snap = w.snapshot()
    var w2 = newWorld()
    w2.restoreComponents(snap, Health, Tags, ArchetypeRef)
    check w2.view(ArchetypeRef).len == 3
    check w2.componentCount(Tags) == 2