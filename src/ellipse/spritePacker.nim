## Deterministic, non-rotating MaxRects packing for sprite atlases.
import std/algorithm

type
  SpriteSize* = tuple[w, h: int]
  SpriteSlot* = tuple[page, x, y: int]
  SpritePacking* = object
    slots*: seq[SpriteSlot]
    pages*: seq[SpriteSize]

  Space = tuple[x, y, w, h: int]

proc contains(a, b: Space): bool =
  a.x <= b.x and a.y <= b.y and a.x + a.w >= b.x + b.w and a.y + a.h >= b.y + b.h

proc occupy(free: var seq[Space], used: Space) =
  var remaining: seq[Space]
  for area in free:
    let right = area.x + area.w
    let bottom = area.y + area.h
    let usedRight = used.x + used.w
    let usedBottom = used.y + used.h
    if used.x >= right or usedRight <= area.x or used.y >= bottom or usedBottom <= area.y:
      remaining.add area
      continue
    if used.x > area.x:
      remaining.add (area.x, area.y, used.x - area.x, area.h)
    if usedRight < right:
      remaining.add (usedRight, area.y, right - usedRight, area.h)
    if used.y > area.y:
      remaining.add (area.x, area.y, area.w, used.y - area.y)
    if usedBottom < bottom:
      remaining.add (area.x, usedBottom, area.w, bottom - usedBottom)
  free.setLen(0)
  for i, candidate in remaining:
    var redundant = false
    for j, area in remaining:
      if i != j and area.contains(candidate) and (area != candidate or j < i):
        redundant = true
        break
    if not redundant:
      free.add candidate

proc packSprites*(sizes: openArray[SpriteSize], limit: int): SpritePacking =
  ## Sizes can include gutters. Slots are returned in input order. Each page
  ## reports its used extent so the caller can upload a tightly sized texture.
  var items: seq[tuple[index: int, size: SpriteSize]]
  for index, size in sizes:
    if size.w <= 0 or size.h <= 0 or size.w > limit or size.h > limit:
      raise newException(ValueError, "Sprite does not fit on an atlas page")
    items.add (index, size)
  items.sort(
    proc(a, b: tuple[index: int, size: SpriteSize]): int =
      cmp(
        (max(b.size.w, b.size.h), min(b.size.w, b.size.h), a.index),
        (max(a.size.w, a.size.h), min(a.size.w, a.size.h), b.index),
      )
  )
  var freePages: seq[seq[Space]]
  result.slots.setLen sizes.len
  for (index, size) in items:
    var best = (high(int), high(int), high(int), high(int), high(int))
    var slot: SpriteSlot
    for page, spaces in freePages:
      for area in spaces:
        let dx = area.w - size.w
        let dy = area.h - size.h
        if dx < 0 or dy < 0:
          continue
        let score = (min(dx, dy), max(dx, dy), page, area.y, area.x)
        if score < best:
          best = score
          slot = (page, area.x, area.y)
    if best[0] == high(int):
      slot = (freePages.len, 0, 0)
      freePages.add @[(0, 0, limit, limit)]
      result.pages.add (0, 0)
    freePages[slot.page].occupy((slot.x, slot.y, size.w, size.h))
    result.slots[index] = slot
    let used = addr result.pages[slot.page]
    used.w = max(used.w, slot.x + size.w)
    used.h = max(used.h, slot.y + size.h)
