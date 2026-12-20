## State for widget-owned transitions, retired with their owner.
import std/[options, tables]
import bumpy, chroma, vmath
import ../layouts
import ./motion

type
  Channel[T] = object
    owner: WidgetId
    state: T
    sampledAt: int64

  BoundsMotion = object
    anchor: WidgetId
    rect: Animated[Rect]

  AnimationChannels* = object
    scalars: Table[WidgetId, Channel[Animated[float32]]]
    vectors: Table[WidgetId, Channel[Animated[Vec2]]]
    rectangles: Table[WidgetId, Channel[Animated[Rect]]]
    colors: Table[WidgetId, Channel[Animated[Color]]]
    bounds: Table[WidgetId, Channel[BoundsMotion]]
    fadeSeen: Table[WidgetId, int]

func channelFrame(frame: AnimationFrame; sampledAt: int64; retargeted: bool): AnimationFrame =
  result = frame
  if retargeted:
    # Time before the new target was declared belongs to the old transition.
    result.dt = 0
  elif frame.speed > 0:
    # Unrelated frames can run between samples of a cached widget region.
    result.dt = frame.speed * (float32(frame.timeNs - sampledAt) / 1e9'f32)

proc sample[T](table: var Table[WidgetId, Channel[Animated[T]]];
               key, owner: WidgetId; start, target: T; transition: Transition;
               frame: AnimationFrame): tuple[value: T, moving: bool] =
  var entry = table.getOrDefault(key)
  if not entry.state.initialized:
    entry = Channel[Animated[T]](owner: owner, state: initAnimated(start, transition),
      sampledAt: frame.timeNs)
  let tick = frame.channelFrame(entry.sampledAt, entry.state.target != target)
  result.moving = entry.state.advanceTo(target, tick)
  result.value = entry.state.value
  entry.sampledAt = frame.timeNs
  table[key] = entry

proc sample*[T](channels: var AnimationChannels; key, owner: WidgetId;
                target: T; transition: Transition;
                frame: AnimationFrame): tuple[value: T, moving: bool] =
  when T is float32: channels.scalars.sample(key, owner, target, target, transition, frame)
  elif T is Vec2: channels.vectors.sample(key, owner, target, target, transition, frame)
  elif T is Rect: channels.rectangles.sample(key, owner, target, target, transition, frame)
  elif T is Color: channels.colors.sample(key, owner, target, target, transition, frame)
  else: {.error: "Use Animated locally for values other than float32, Vec2, Rect and Color".}

proc sampleFade*(channels: var AnimationChannels; key: WidgetId;
                 start, target: float32; transition: Transition;
                 frame: AnimationFrame; frameIndex: int): tuple[value: float32, moving: bool] =
  channels.fadeSeen[key] = frameIndex
  channels.scalars.sample(key, WidgetId(), start, target, transition, frame)

proc forgetFade*(channels: var AnimationChannels; key: WidgetId) =
  channels.scalars.del(key)
  channels.fadeSeen.del(key)

proc expireFades*(channels: var AnimationChannels; frameIndex: int) =
  var expired: seq[WidgetId]
  for key, seen in channels.fadeSeen:
    # A settled fade should survive an idle owner without replaying.
    if seen < frameIndex - 3600:
      expired.add key
  for key in expired:
    channels.forgetFade(key)

proc prune[T](table: var Table[WidgetId, Channel[T]];
              live: proc(id: WidgetId): bool {.closure.}) =
  var dead: seq[WidgetId]
  for key, entry in table:
    if entry.owner != WidgetId() and not live(entry.owner):
      dead.add key
  for key in dead:
    table.del(key)

proc prune*(channels: var AnimationChannels;
            live: proc(id: WidgetId): bool {.closure.}) =
  channels.scalars.prune(live)
  channels.vectors.prune(live)
  channels.rectangles.prune(live)
  channels.colors.prune(live)
  channels.bounds.prune(live)

func relativeBounds(layout: LayoutState; anchor: WidgetId; origin: Rect): Option[Rect] =
  let bounds = layout.widgetBounds(anchor)
  if bounds.isSome:
    let b = bounds.get
    some(rect(b.x - origin.x, b.y - origin.y, b.w, b.h))
  else:
    none(Rect)

proc sampleBounds*(channels: var AnimationChannels; owner, anchor: WidgetId;
                   layout: LayoutState; transition: Transition;
                   frame: AnimationFrame): Option[Rect] =
  ## Follow a changing anchor inside owner. A rectangle is returned only while
  ## in transit. At rest paint on the anchor itself, using this frame's layout.
  if anchor == WidgetId():
    channels.bounds.del(owner)
    return
  var entry = channels.bounds.getOrDefault(owner)
  entry.owner = owner
  let origin = layout.widgetBounds(owner)
  if frame.enabled and origin.isSome:
    let target = layout.relativeBounds(anchor, origin.get)
    if target.isSome:
      if not entry.state.rect.moving and entry.state.anchor != anchor:
        let previous = layout.relativeBounds(entry.state.anchor, origin.get)
        if previous.isSome:
          entry.state.rect = initAnimated(previous.get, transition)
      if entry.state.rect.moving or entry.state.anchor != anchor:
        let tick = frame.channelFrame(entry.sampledAt, entry.state.anchor != anchor)
        if entry.state.rect.advanceTo(target.get, tick):
          result = some(entry.state.rect.value)
  if result.isNone:
    entry.state.rect = Animated[Rect]()
  entry.state.anchor = anchor
  entry.sampledAt = frame.timeNs
  channels.bounds[owner] = entry
