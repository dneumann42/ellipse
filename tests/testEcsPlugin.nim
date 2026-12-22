import std/[os, unittest]
import ellipse/applications

type
  Position = object
    x, y: float
  Health = object
    hp: int

var dirCounter: int
var createdDirs: seq[string]

proc uniqueAppId(): string =
  inc dirCounter
  "ellipse-ecs-plugin-tests-" & $getCurrentProcessId() & "-" & $dirCounter

proc track(managerApplicationId: string) =
  let dir = applicationDirectory(managerApplicationId)
  if dir notin createdDirs:
    createdDirs.add(dir)

proc cleanupDirs() =
  for dir in createdDirs:
    if dirExists(dir):
      removeDir(dir)
  createdDirs = @[]

proc defineEnemy(cat: var ArchetypeCatalog) =
  cat.define("enemy") do (b):
    b.add(Position(x: 1, y: 2))
    b.add(Health(hp: 30))
    b.tag("hostile")

suite "ecs ellipse plugin integration":
  test "catalog.touchAll prepares decoders for snapshot restore":
    var w1 = newWorld()
    var cat1 = newArchetypeCatalog()
    defineEnemy(cat1)
    let e = cat1.spawn(w1, "enemy")
    let snap = w1.snapshot()
    var w2 = newWorld()
    var cat2 = newArchetypeCatalog()
    defineEnemy(cat2)
    # Without touching types the fresh world cannot decode yet.
    expect(SerializationError):
      w2.restore(snap)
    cat2.touchAll(w2)
    w2.restore(snap)
    check w2.alive(e)
    check w2.get(e, Health).hp == 30
    check w2.get(e, ArchetypeRef).name == "enemy"
    check w2.get(e, Tags).values == @["hostile"]

  test "built-in Ecs plugin initializes states and persists snapshot":
    let appId = uniqueAppId()
    var data = ApplicationDataManager.init(appId, Nif)
    track(appId)
    var config = ApplicationConfig(applicationId: appId,
                                   title: "ecs plugin test",
                                   ecsSection: "ecs")
    # order -200 init hook
    var world: World
    var catalog: ArchetypeCatalog
    var spawner: Spawner
    loadEcs(world, catalog, spawner)
    check not world.isNil
    check not catalog.isNil
    check not spawner.isNil
    defineEnemy(catalog)
    discard spawner.spawn("enemy")
    discard spawner.spawn("enemy") do (b):
      b.set(Health(hp: 99))
    # unload hook saves when ecsSection is set
    unloadEcs(world, data, config)
    check data.hasSection("ecs")
    # fresh session: init, define (as a load hook would), restore hook
    var world2: World
    var catalog2: ArchetypeCatalog
    var spawner2: Spawner
    loadEcs(world2, catalog2, spawner2)
    defineEnemy(catalog2)
    loadEcs(world2, catalog2, data, config)
    check world2.entityCount == 2
    check world2.view(Health).len == 2
    var bossHp = 0
    world2.forEach(Health) do (e, h):
      bossHp = max(bossHp, h.hp)
    check bossHp == 99
    # disabled section: unload writes nothing, restore is a no-op
    var configOff = ApplicationConfig(applicationId: appId)
    check configOff.ecsSection.len == 0
    data.deleteSection("ecs")
    unloadEcs(world2, data, configOff)
    check not data.hasSection("ecs")
    var world3: World
    var catalog3: ArchetypeCatalog
    var spawner3: Spawner
    loadEcs(world3, catalog3, spawner3)
    loadEcs(world3, catalog3, data, configOff)
    check world3.entityCount == 0
    cleanupDirs()