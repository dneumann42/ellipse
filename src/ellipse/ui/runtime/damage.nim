import bumpy, vmath

type
  Damage* = object
    rects: seq[Rect]
    full*: bool

func empty(area: Rect): bool = not (area.w > 0 and area.h > 0)

func union(a, b: Rect): Rect =
  let x0 = min(a.x, b.x)
  let y0 = min(a.y, b.y)
  rect(x0, y0, max(a.x + a.w, b.x + b.w) - x0, max(a.y + a.h, b.y + b.h) - y0)

func intersects*(a, b: Rect): bool =
  a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h

func area(r: Rect): float32 = max(r.w, 0) * max(r.h, 0)

func pending*(damage: Damage): bool = damage.full or damage.rects.len > 0

func covers*(damage: Damage; bounds: Rect): bool =
  if damage.full: return true
  for area in damage.rects:
    if area.intersects(bounds): return true

proc add*(damage: var Damage; area: Rect) =
  if damage.full or area.empty: return
  damage.rects.add area

proc addFull*(damage: var Damage) =
  damage.full = true
  damage.rects.setLen(0)

proc clear*(damage: var Damage) =
  damage.full = false
  damage.rects.setLen(0)

func snap(area, viewport: Rect; bleed: float32): Rect =
  let x0 = max(floor(area.x - bleed), viewport.x)
  let y0 = max(floor(area.y - bleed), viewport.y)
  let x1 = min(ceil(area.x + area.w + bleed), viewport.x + viewport.w)
  let y1 = min(ceil(area.y + area.h + bleed), viewport.y + viewport.h)
  rect(x0, y0, x1 - x0, y1 - y0)

proc take*(damage: var Damage; viewport: Rect; bleed = 2'f32; cap = 12;
           fullFraction = 1'f32; slack = 1.25'f32): tuple[rects: seq[Rect], full: bool] =
  defer: damage.clear()
  if damage.full:
    return (@[viewport], true)
  var rects: seq[Rect]
  for area in damage.rects:
    let snapped = area.snap(viewport, bleed)
    if not snapped.empty: rects.add snapped
  var merged = true
  while merged:
    merged = false
    block search:
      for i in 0 ..< rects.len:
        for j in i + 1 ..< rects.len:
          let joined = union(rects[i], rects[j])
          if rects[i].intersects(rects[j]) or
              joined.area <= (rects[i].area + rects[j].area) * slack:
            rects[i] = joined
            rects.del(j)
            merged = true
            break search
  while rects.len > cap:
    var best = (0, 1)
    var growth = Inf.float32
    for i in 0 ..< rects.len:
      for j in i + 1 ..< rects.len:
        let extra = union(rects[i], rects[j]).area - rects[i].area - rects[j].area
        if extra < growth:
          growth = extra
          best = (i, j)
    rects[best[0]] = union(rects[best[0]], rects[best[1]])
    rects.del(best[1])
  if fullFraction < 1'f32:
    var total = 0'f32
    for r in rects: total += r.area
    if total >= viewport.area * fullFraction:
      return (@[viewport], true)
  (rects, rects.len == 1 and rects[0] == viewport)
