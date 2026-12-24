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
    var w1 = newEcs()
    var cat1 = newArchetypeCatalog()
    defineEnemy(cat1)
    let e = cat1.spawn(w1, "enemy")
    let snap = w1.snapshot()
    var w2 = newEcs()
    var cat2 = newArchetypeCatalog()
    defineEnemy(cat2)
    # Without touching types the fresh ecs cannot decode yet.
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
    var ecs: Ecs
    var catalog: ArchetypeCatalog
    var spawner: Spawner
    loadEcs(ecs, catalog, spawner)
    check not ecs.isNil
    check not catalog.isNil
    check not spawner.isNil
    defineEnemy(catalog)
    discard spawner.spawn("enemy")
    discard spawner.spawn("enemy") do (b):
      b.set(Health(hp: 99))
    # unload hook saves when ecsSection is set
    unloadEcs(ecs, data, config)
    check data.hasSection("ecs")
    # fresh session: init, define (as a load hook would), restore hook
    var ecs2: Ecs
    var catalog2: ArchetypeCatalog
    var spawner2: Spawner
    loadEcs(ecs2, catalog2, spawner2)
    defineEnemy(catalog2)
    loadEcs(ecs2, catalog2, data, config)
    check ecs2.entityCount == 2
    check ecs2.view(Health).len == 2
    var bossHp = 0
    ecs2.forEach(Health) do (e, h):
      bossHp = max(bossHp, h.hp)
    check bossHp == 99
    # disabled section: unload writes nothing, restore is a no-op
    var configOff = ApplicationConfig(applicationId: appId)
    check configOff.ecsSection.len == 0
    data.deleteSection("ecs")
    unloadEcs(ecs2, data, configOff)
    check not data.hasSection("ecs")
    var ecs3: Ecs
    var catalog3: ArchetypeCatalog
    var spawner3: Spawner
    loadEcs(ecs3, catalog3, spawner3)
    loadEcs(ecs3, catalog3, data, configOff)
    check ecs3.entityCount == 0
    cleanupDirs()
