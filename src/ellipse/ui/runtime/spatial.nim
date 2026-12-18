import std/tables
import bumpy, vmath
import ../widgetIds
import ./interest

type
  SpatialEntry* = object
    owner*: int
    area*: Rect
    layer*: int
    depth*: int
    kind*: int
    cursor*: CursorKind
    id*: WidgetId

  SpatialGrid* = object
    cell: float32
    cells: Table[(int32, int32), seq[int]]
    entries: Table[int, seq[SpatialEntry]]

func cellSize(grid: SpatialGrid): float32 =
  if grid.cell > 0: grid.cell else: 64'f32

iterator covered(grid: SpatialGrid; area: Rect): (int32, int32) =
  let size = grid.cellSize
  let x0 = int32(floor(area.x / size))
  let y0 = int32(floor(area.y / size))
  let x1 = int32(floor((area.x + max(area.w, 0) - 0.001'f32) / size))
  let y1 = int32(floor((area.y + max(area.h, 0) - 0.001'f32) / size))
  for y in y0 .. max(y0, y1):
    for x in x0 .. max(x0, x1):
      yield (x, y)

proc remove*(grid: var SpatialGrid; owner: int) =
  var previous: seq[SpatialEntry]
  if not grid.entries.pop(owner, previous): return
  for entry in previous:
    for cell in grid.covered(entry.area):
      if cell in grid.cells:
        let at = grid.cells[cell].find(owner)
        if at >= 0: grid.cells[cell].del(at)
        if grid.cells[cell].len == 0: grid.cells.del(cell)

proc set*(grid: var SpatialGrid; owner: int; entries: sink seq[SpatialEntry]) =
  grid.remove(owner)
  var kept: seq[SpatialEntry]
  for entry in entries:
    if entry.area.w > 0 and entry.area.h > 0 and entry.area.w < 1e7 and entry.area.h < 1e7:
      kept.add entry
  if kept.len == 0: return
  for entry in kept:
    for cell in grid.covered(entry.area):
      if owner notin grid.cells.mgetOrPut(cell, @[]):
        grid.cells[cell].add owner
  grid.entries[owner] = kept

func contains(area: Rect; point: Vec2): bool =
  point.x >= area.x and point.x < area.x + area.w and
    point.y >= area.y and point.y < area.y + area.h

proc hit*(grid: SpatialGrid; point: Vec2): int =
  result = -1
  let size = grid.cellSize
  let cell = (int32(floor(point.x / size)), int32(floor(point.y / size)))
  var best = (-1, -1)
  if cell in grid.cells:
    for owner in grid.cells[cell]:
      for entry in grid.entries.getOrDefault(owner):
        if entry.area.contains(point) and (entry.layer, entry.depth) > best:
          best = (entry.layer, entry.depth)
          result = owner

proc query*(grid: SpatialGrid; point: Vec2): seq[SpatialEntry] =
  let size = grid.cellSize
  let cell = (int32(floor(point.x / size)), int32(floor(point.y / size)))
  if cell in grid.cells:
    for owner in grid.cells[cell]:
      for entry in grid.entries.getOrDefault(owner):
        if entry.area.contains(point): result.add entry

func contains*(entry: SpatialEntry; point: Vec2): bool = entry.area.contains(point)
