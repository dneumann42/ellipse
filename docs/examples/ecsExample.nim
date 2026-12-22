## Ellipse ECS end-to-end example. Run from the repo root:
##   nim c -r --path:src docs/examples/ecsExample.nim
import std/[strformat, unittest]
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

var world = newWorld()
let hero = world.spawnWith(Position(x: 1, y: 2))
discard world.add(hero, Velocity(x: 3, y: 0))
discard world.add(hero, Health(hp: 10))
discard world.add(hero, Label(text: "hero"))

let npc = world.spawnWith(Position(x: 9, y: 9))
discard world.add(npc, Health(hp: 2))

world.get(hero, Position).x = 4
echo fmt"hero at x={world.get(hero, Position).x}, label={world.get(hero, Label).text}"

for (e, pos, vel) in world.view(Position, Velocity).typed:
  pos.x += vel.x
  echo fmt"moved {e} to x={pos.x}"

world.forEach(Position, Health) do (e, pos, hp):
  hp.hp -= 1

let strong = world.withPredicate(Health) do (e, h):
  h.hp > 5
echo fmt"strong entities: {strong.len} (rebuilds={strong.rebuilds})"

var snapWorld = newWorld()
snapWorld.restoreComponents(world.snapshot(), Position, Velocity, Health, Label)
check snapWorld.get(hero, Health).hp == 9
check snapWorld.alive(npc)
echo "snapshot restore OK"