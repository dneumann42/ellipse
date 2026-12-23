## Sample ellipse project plugin using the ECS/catalog states provided
## by ellipse/applications. Compile-checked by `nimble ecsPluginTest`
## (nim check only -- never build/run it as a test binary: it starts
## the full GUI app). Named without the test.* prefix so nimble test
## discovery does not execute it. Run normally with a display via
## startApplication.
import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

type
  Position = object
    x, y: float
  Velocity = object
    x, y: float
  Health = object
    hp: int

plugin App:
  proc load(app: var Application, catalog: var ArchetypeCatalog,
            spawner: var Spawner) =
    discard app.setWindowTitle("ecs plugin sample")
    catalog.define("enemy") do (b):
      b.add(Position(x: 0, y: 0))
      b.add(Velocity(x: 1, y: 0))
      b.add(Health(hp: 30))
      b.tag("hostile")
    discard spawner.spawn("enemy")
    discard spawner.spawn("enemy") do (b):
      b.set(Health(hp: 99))

  proc update(ecs: Ecs) =
    ecs.forEach(Position, Velocity) do (e, pos, vel):
      pos.x += vel.x

  proc buildUi(ui: var WidgetUi, root: var WidgetNode, ecs: Ecs) =
    let foes = ecs.withPredicate(Health) do (e, h):
      h.hp > 50
    root = ui.build:
      column(gap = 12'px, padding = 20'px):
        Label("ecs plugin sample", size = 26, height = 40)
        Label("entities: " & $ecs.entityCount, size = 16)
        Label("strong foes: " & $foes.len, size = 16)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "ecsPluginSample", title: "ecs plugin sample",
    size: vec2(640, 420), ecsSection: "ecs"))