## Ellipse ECS: zero-registration entities/components, cached views,
## predicate queries, and snapshots through the ellipse serialization
## framework. See docs/ecs.md.
##
##   var ecs = newEcs()
##   let e = ecs.spawnWith(Position(x: 1, y: 2))
##   discard ecs.add(e, Velocity(x: 1, y: 0))
##   for (id, pos, vel) in ecs.view(Position, Velocity):
##     pos.x += vel.x
##   ecs.saveToManager(manager)   # snapshot to disk, later sessions

import ./ecs/[archetypes, core, serialization, types, views]

export archetypes, core, serialization, types, views