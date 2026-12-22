## Ellipse ECS: zero-registration entities/components, cached views,
## predicate queries, and snapshots through the ellipse serialization
## framework. See docs/ecs.md.
##
##   var world = newWorld()
##   let e = world.spawnWith(Position(x: 1, y: 2))
##   discard world.add(e, Velocity(x: 1, y: 0))
##   for (id, pos, vel) in world.view(Position, Velocity).typed:
##     pos.x += vel.x
##   world.saveToManager(manager)   # snapshot to disk, later sessions

import ./ecs/[archetypes, core, serialization, types, views]

export archetypes, core, serialization, types, views