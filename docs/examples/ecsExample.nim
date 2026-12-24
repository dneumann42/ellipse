## Ellipse ECS end-to-end example. Run from the repo root:
##   nim c -r --path:src docs/examples/ecsExample.nim
import std/[strformat, unittest]
import ellipse/ecs as ellipseEcs

type
  Position = object
    x, y: float
  Velocity = object
    x, y: float
  Health = object
    hp: int
  Label = object
    text: string

var ecs = newEcs()
let hero = ecs.spawnWith(Position(x: 1, y: 2))
discard ecs.add(hero, Velocity(x: 3, y: 0))
discard ecs.add(hero, Health(hp: 10))
discard ecs.add(hero, Label(text: "hero"))

let npc = ecs.spawnWith(Position(x: 9, y: 9))
discard ecs.add(npc, Health(hp: 2))

ecs.get(hero, Position).x = 4
echo fmt"hero at x={ecs.get(hero, Position).x}, label={ecs.get(hero, Label).text}"

for (e, pos, vel) in ecs.view(Position, Velocity):
  pos.x += vel.x
  echo fmt"moved {e} to x={pos.x}"

ecs.forEach(Position, Health) do (e, pos, hp):
  hp.hp -= 1

let strong = ecs.withPredicate(Health) do (e, h):
  h.hp > 5
echo fmt"strong entities: {strong.len} (rebuilds={strong.rebuilds})"

var snapWorld = newEcs()
snapWorld.restoreComponents(ecs.snapshot(), Position, Velocity, Health, Label)
check snapWorld.get(hero, Health).hp == 9
check snapWorld.alive(npc)
echo "snapshot restore OK"
