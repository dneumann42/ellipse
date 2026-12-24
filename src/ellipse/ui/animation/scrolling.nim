import ./motion

const
  ScrollFollowStiffness* = 280'f32
  ScrollFollowRatio* = 0.92'f32
  ScrollBounceStiffness* = 210'f32
  ScrollBounceRatio* = 0.55'f32
  ScrollKickGain* = 6'f32 ## px/s of spring velocity per px of overscroll intent
  ScrollRubberPx* = 48'f32 ## overscroll distance that halves the kick again

func scrollResist*(overscroll: float32): float32 =
  ## diminishing-returns factor for repeated overscroll kicks: the
  ## further content is already stretched past the bound, the less
  ## each new one bites. `overscroll` is the distance past the bound.
  1 / (1 + max(0'f32, overscroll) / ScrollRubberPx)

type ScrollSpring* = object
  ## Runtime scroll state for both full-content and windowed views.
  ## `target` is the logical destination (always in bounds), the spring
  ## value is the display offset (may overscroll past either bound).
  ## wheel input retargets; excess past a bound becomes a velocity kick
  ## (rubber band) instead of destination, so overscroll always springs
  ## back with no idle timers. `bouncing` latches under-damped bounce
  ## params while returning to the overshot bound; it clears when the
  ## spring settles or the destination moves away from that bound, so
  ## ordinary travel never inherits the bounce.
  target*: float32
  anim*: Animated[float32]
  bouncing*: bool
  limit*: float32 ## last seen scrollable range (park-on-shrink, below)
  limitKnown*: bool

func shownOffset*(s: ScrollSpring): float32 =
  if s.anim.initialized: s.anim.value else: s.target

proc scrollSpringInit*(s: var ScrollSpring; at: float32) =
  if s.anim.initialized: return
  s.anim = initAnimated(at, spring(ScrollFollowStiffness,
    springDampingFor(ScrollFollowStiffness, ScrollFollowRatio), epsilon = 0.02'f32))
  s.target = at

proc scrollSpringLimitChanged*(s: var ScrollSpring; limit: float32) =
  ## the scrollable range changed under us (content replaced/resized,
  ## viewport resized): if the destination fell out of the new range,
  ## park instantly at the clamped spot instead of springing across
  ## the new document. Legit overscroll tugs (destination in range)
  ## are untouched.
  if s.limitKnown and limit != s.limit and
      (s.target > limit or s.target < 0'f32):
    s.target = clamp(s.target, 0'f32, limit)
    s.anim.snapTo(clamp(s.shownOffset, 0'f32, limit))
    s.bouncing = false
  s.limit = limit
  s.limitKnown = true

proc scrollSpringSnap*(s: var ScrollSpring; v, limit: float32) =
  ## display and destination land on v now (scrollbar drags, parking);
  ## display may sit past the bounds, destination always clamps.
  s.scrollSpringInit(v)
  s.target = clamp(v, 0'f32, limit)
  s.anim.snapTo(v)
  s.bouncing = false
  s.limit = limit
  s.limitKnown = true

proc scrollSpringRetarget*(s: var ScrollSpring; rawTarget, limit: float32): bool =
  ## aim at rawTarget (caller-accumulated wheel/offset): true when the
  ## destination moved or overscroll was kicked. Excess past a bound
  ## becomes a rubber-resisted velocity kick, never destination.
  s.scrollSpringInit(s.target)
  s.scrollSpringLimitChanged(limit)
  let clamped = clamp(rawTarget, 0'f32, limit)
  let excess = rawTarget - clamped
  if excess != 0'f32:
    let shown = s.anim.value
    let over = if excess > 0: max(0'f32, shown - limit) else: max(0'f32, -shown)
    s.anim.kick(excess * ScrollKickGain * scrollResist(over))
    s.bouncing = true
  let changed = clamped != s.target
  s.target = clamped
  if changed and excess == 0'f32:
    ## destination moved off the bound: this is ordinary follow
    ## travel, not the return from an overscroll tug, so drop the
    ## bounce params now instead of at settle (which continued
    ## scrolling never reaches). a fling whose destination lands
    ## on the bound (excess) still tugs out past it on arrival.
    s.bouncing = false
  changed or excess != 0'f32

proc scrollSpringWheel*(s: var ScrollSpring; delta, limit: float32): bool =
  s.scrollSpringRetarget(s.target + delta, limit)

proc scrollSpringStep*(s: var ScrollSpring; dt, limit: float32): bool =
  ## advance one frame; true while still moving. The animations-disabled
  ## snap is the caller's job (it owns the enabled flag / dt source).
  if not s.anim.initialized: return false
  s.scrollSpringLimitChanged(limit)
  s.target = clamp(s.target, 0'f32, limit)
  ## only latch bounce when the display is past the bound the
  ## destination sits on; past a bound while travelling away from
  ## it (mid-return wheel reversal) keeps the follow params
  if (s.anim.value < 0'f32 and s.target == 0'f32) or
      (s.anim.value > limit and s.target == limit):
    s.bouncing = true
  if s.bouncing:
    s.anim.setSpring(ScrollBounceStiffness,
      springDampingFor(ScrollBounceStiffness, ScrollBounceRatio))
  else:
    s.anim.setSpring(ScrollFollowStiffness,
      springDampingFor(ScrollFollowStiffness, ScrollFollowRatio))
  s.anim.setTarget(s.target)
  result = s.anim.update(dt)
  if not result:
    s.bouncing = false
