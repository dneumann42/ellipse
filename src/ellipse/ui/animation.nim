## call update() once per frame with dt (already speed-scaled), paint a.value.
## retargeting starts from the current value, never the old target - that's
## what makes cursor glides / hover lerps work when target changes mid-flight.
## modes: amTween fixed-duration via Curve, amDamp exp smoothing (default, never
## overshoots), amSpring oscillator (overshoots if under-damped).

import std/math
import bumpy, chroma, vmath

type
  Curve* = enum
    ## input clamped 0..1, output isn't (Back/Elastic overshoot)
    EaseLinear, EaseInQuad, EaseOutQuad, EaseInOutQuad,
    EaseInCubic, EaseOutCubic, EaseInOutCubic,
    EaseInQuart, EaseOutQuart, EaseInOutQuart,
    EaseInSine, EaseOutSine, EaseInOutSine,
    EaseInBack, EaseOutBack, EaseInOutBack,
    EaseInBounce, EaseOutBounce, EaseInOutBounce,
    EaseInElastic, EaseOutElastic, EaseInOutElastic

  AnimMode* = enum
    amTween, amDamp, amSpring

  Animated*[T] = object
    value*: T
    target*: T
    mode*: AnimMode
    curve*: Curve
    duration*: float32
    delay*: float32
    rate*: float32
    rateB*: float32    ## Vec2 second axis; 0 = use rate
    stiffness*: float32
    damping*: float32   ## critically damped at 2*sqrt(k)
    epsilon*: float32
    initialized*: bool
    fromVal: T
    elapsed: float32
    delayLeft: float32
    active: bool
    vel: T

const
  backS = 1.70158'f32
  c4 = 2'f32 * Pi.float32 / 3'f32
  c5 = 2'f32 * Pi.float32 / 4.5'f32

func easeOutBounce(x: float32): float32 =
  const n1 = 7.5625'f32
  const d1 = 2.75'f32
  if x < 1 / d1:
    n1 * x * x
  elif x < 2 / d1:
    let y = x - 1.5'f32 / d1
    n1 * y * y + 0.75'f32
  elif x < 2.5'f32 / d1:
    let y = x - 2.25'f32 / d1
    n1 * y * y + 0.9375'f32
  else:
    let y = x - 2.625'f32 / d1
    n1 * y * y + 0.984375'f32

func applyCurve*(curve: Curve; t: float32): float32 =
  let x = clamp(t, 0'f32, 1'f32)
  case curve
  of EaseLinear:
    x
  of EaseInQuad:
    x * x
  of EaseOutQuad:
    1 - (1 - x) * (1 - x)
  of EaseInOutQuad:
    if x < 0.5'f32: 2 * x * x
    else:
      let y = 1 - x
      1 - 2 * y * y
  of EaseInCubic:
    x * x * x
  of EaseOutCubic:
    let y = 1 - x
    1 - y * y * y
  of EaseInOutCubic:
    if x < 0.5'f32: 4 * x * x * x
    else:
      let y = -2 * x + 2
      1 - y * y * y / 2
  of EaseInQuart:
    let x2 = x * x
    x2 * x2
  of EaseOutQuart:
    let y = 1 - x
    let y2 = y * y
    1 - y2 * y2
  of EaseInOutQuart:
    if x < 0.5'f32:
      let x2 = x * x
      8 * x2 * x2
    else:
      let y = 1 - x
      let y2 = y * y
      1 - 8 * y2 * y2
  of EaseInSine:
    1 - cos(x * Pi.float32 / 2)
  of EaseOutSine:
    sin(x * Pi.float32 / 2)
  of EaseInOutSine:
    -(cos(Pi.float32 * x) - 1) / 2
  of EaseInBack:
    let s = backS
    (s + 1) * x * x * x - s * x * x
  of EaseOutBack:
    let s = backS
    let y = x - 1
    1 + (s + 1) * y * y * y + s * y * y
  of EaseInOutBack:
    let s = backS * 1.525'f32
    if x < 0.5'f32:
      let y = 2 * x
      y * y * ((s + 1) * y - s) / 2
    else:
      let y = 2 * x - 2
      (y * y * ((s + 1) * y + s) + 2) / 2
  of EaseOutBounce:
    easeOutBounce(x)
  of EaseInBounce:
    1 - easeOutBounce(1 - x)
  of EaseInOutBounce:
    if x < 0.5'f32: (1 - easeOutBounce(1 - 2 * x)) / 2
    else: (1 + easeOutBounce(2 * x - 1)) / 2
  of EaseOutElastic:
    if x == 0: 0'f32
    elif x == 1: 1'f32
    else: pow(2'f32, -10 * x) * sin((x * 10 - 0.75'f32) * c4) + 1
  of EaseInElastic:
    if x == 0: 0'f32
    elif x == 1: 1'f32
    else: -pow(2'f32, 10 * x - 10) * sin((x * 10 - 10.75'f32) * c5)
  of EaseInOutElastic:
    if x == 0: 0'f32
    elif x == 1: 1'f32
    elif x < 0.5'f32:
      -pow(2'f32, 20 * x - 10) * sin((20 * x - 11.125'f32) * c5) / 2
    else:
      pow(2'f32, -20 * x + 10) * sin((20 * x - 11.125'f32) * c5) / 2 + 1

func lerp*(a, b: float32; t: float32): float32 {.inline.} =
  a + (b - a) * t

func lerp*(a, b: Vec2; t: float32): Vec2 {.inline.} =
  a + (b - a) * t

func lerp*(a, b: Rect; t: float32): Rect {.inline.} =
  rect(lerp(a.x, b.x, t), lerp(a.y, b.y, t),
       lerp(a.w, b.w, t), lerp(a.h, b.h, t))

func lerp*(a, b: Color; t: float32): Color {.inline.} =
  ## clamp channels - overshooting curves (Back) would push colour out of gamut
  color(clamp(lerp(a.r, b.r, t), 0'f32, 1'f32),
        clamp(lerp(a.g, b.g, t), 0'f32, 1'f32),
        clamp(lerp(a.b, b.b, t), 0'f32, 1'f32),
        clamp(lerp(a.a, b.a, t), 0'f32, 1'f32))

func withAlpha*(c: Color; alpha: float32): Color {.inline.} =
  color(c.r, c.g, c.b, clamp(c.a * alpha, 0'f32, 1'f32))

proc addOf[T](a, b: T): T =
  when T is Color:
    color(a.r + b.r, a.g + b.g, a.b + b.b, a.a + b.a)
  elif T is Rect:
    rect(a.x + b.x, a.y + b.y, a.w + b.w, a.h + b.h)
  else:
    a + b

proc subOf[T](a, b: T): T =
  when T is Color:
    color(a.r - b.r, a.g - b.g, a.b - b.b, a.a - b.a)
  elif T is Rect:
    rect(a.x - b.x, a.y - b.y, a.w - b.w, a.h - b.h)
  else:
    a - b

proc scaleOf[T](a: T; k: float32): T =
  when T is Color:
    color(a.r * k, a.g * k, a.b * k, a.a * k)
  elif T is Rect:
    rect(a.x * k, a.y * k, a.w * k, a.h * k)
  else:
    a * k

proc distOf[T](a, b: T): float32 =
  when T is Color:
    max(max(abs(a.r - b.r), abs(a.g - b.g)), max(abs(a.b - b.b), abs(a.a - b.a)))
  elif T is Rect:
    max(max(abs(a.x - b.x), abs(a.y - b.y)), max(abs(a.w - b.w), abs(a.h - b.h)))
  elif T is Vec2:
    max(abs(a.x - b.x), abs(a.y - b.y))
  else:
    abs(a - b)

proc zeroOf[T](): T =
  var z: T
  z

proc initAnimated*[T](initial: T; mode: AnimMode = amDamp;
                      curve: Curve = EaseOutCubic;
                      duration = 0.25'f32; delay = 0'f32;
                      rate = 14'f32; stiffness = 180'f32;
                      damping = 16'f32; epsilon = 0.01'f32;
                      rateB = 0'f32): Animated[T] =
  result = Animated[T](value: initial, target: initial, mode: mode,
    curve: curve, duration: max(duration, 0.001'f32),
    delay: max(delay, 0'f32), rate: max(rate, 0.01'f32),
    rateB: max(rateB, 0'f32),
    stiffness: max(stiffness, 0.001'f32), damping: max(damping, 0'f32),
    epsilon: max(epsilon, 0.0001'f32), initialized: true)
  result.elapsed = result.duration
  result.fromVal = initial

proc setTarget*[T](a: var Animated[T]; target: T) =
  ## no-op if target unchanged, so safe to call every frame. tweens restart from current value.
  if not a.initialized:
    a.snapTo(target)
    return
  if a.target == target:
    return
  a.target = target
  if a.mode == amTween:
    a.fromVal = a.value
    a.elapsed = 0
    a.delayLeft = a.delay
    a.active = true

proc restart*[T](a: var Animated[T]) =
  if not a.initialized: return
  a.fromVal = a.value
  a.elapsed = 0
  a.delayLeft = a.delay
  a.active = a.mode == amTween

proc snapTo*[T](a: var Animated[T]; v: T) =
  a.value = v
  a.target = v
  a.fromVal = v
  a.vel = zeroOf[T]()
  a.elapsed = a.duration
  a.delayLeft = 0
  a.active = false
  a.initialized = true

proc snapValue*[T](a: var Animated[T]; v: T) =
  ## teleport value, keep target - spring/tween travels back (bounce kick). vel resets.
  a.value = v
  a.fromVal = v
  a.vel = zeroOf[T]()
  if a.mode == amTween:
    a.elapsed = 0
    a.delayLeft = a.delay
    a.active = true

proc kick*[T](a: var Animated[T]; impulse: T) =
  ## add velocity without touching value/target: a flick, or the tug of
  ## wheel input past a scroll bound (rubber-band overscroll). Springs
  ## carry the impulse into motion; it decays with the spring itself.
  if not a.initialized: return
  a.vel = addOf(a.vel, impulse)

proc setSpring*[T](a: var Animated[T]; stiffness, damping: float32) =
  ## retune a live spring (e.g. follow -> bounce damping on overscroll)
  a.stiffness = max(stiffness, 0.001'f32)
  a.damping = max(damping, 0'f32)
  if a.mode != amSpring and a.initialized:
    a.mode = amSpring

func springDampingFor*(stiffness, ratio: float32): float32 =
  ## damping giving damping-ratio `ratio` at `stiffness`: 1 = critical
  ## (fastest settle, no overshoot), <1 under-damped (bounces past target)
  2 * ratio * sqrt(max(stiffness, 0'f32))

const
  scrollFollowStiffness* = 280'f32
  scrollFollowRatio* = 0.92'f32
  scrollBounceStiffness* = 210'f32
  scrollBounceRatio* = 0.55'f32
  scrollKickGain* = 6'f32 ## px/s of spring velocity per px of overscroll intent
  scrollRubberPx* = 48'f32 ## overscroll distance that halves the kick again

func scrollResist*(overscroll: float32): float32 =
  ## diminishing-returns factor for repeated overscroll kicks: the
  ## further content is already stretched past the bound, the less
  ## each new one bites. `overscroll` is the distance past the bound.
  1 / (1 + max(0'f32, overscroll) / scrollRubberPx)

func velocity*[T](a: Animated[T]): T = a.vel

func moving*[T](a: Animated[T]): bool =
  if not a.initialized: return false
  case a.mode
  of amTween:
    a.active and (a.delayLeft > 0 or a.elapsed < a.duration)
  of amDamp:
    distOf(a.value, a.target) > a.epsilon
  of amSpring:
    distOf(a.value, a.target) > a.epsilon or
      distOf(a.vel, zeroOf[T]()) > max(0.05'f32, a.epsilon * 8)

func settled*[T](a: Animated[T]): bool = not a.moving

proc update*[T](a: var Animated[T]; dt: float32): bool =
  ## dt already speed-scaled. clamped to 0.1s so a stall doesn't teleport. true = still moving
  if not a.initialized: return false
  let step = clamp(dt, 0'f32, 0.1'f32)
  case a.mode
  of amTween:
    if not a.active: return false
    var stepLeft = step
    if a.delayLeft > 0:
      let used = min(stepLeft, a.delayLeft)
      a.delayLeft -= used
      stepLeft -= used
    a.elapsed += stepLeft
    let t = clamp(a.elapsed / a.duration, 0'f32, 1'f32)
    a.value = lerp(a.fromVal, a.target, applyCurve(a.curve, t))
    if t >= 1:
      a.value = a.target
      a.active = false
      return false
    true
  of amDamp:
    if distOf(a.value, a.target) <= a.epsilon:
      a.value = a.target
      return false
    when T is Vec2:
      if a.rateB > 0:
        let alphaX = (1 - exp(-float64(a.rate * step))).float32
        let alphaY = (1 - exp(-float64(a.rateB * step))).float32
        a.value = vec2(lerp(a.value.x, a.target.x, alphaX),
                       lerp(a.value.y, a.target.y, alphaY))
      else:
        let alpha = (1 - exp(-float64(a.rate * step))).float32
        a.value = lerp(a.value, a.target, alpha)
    else:
      let alpha = (1 - exp(-float64(a.rate * step))).float32
      a.value = lerp(a.value, a.target, alpha)
    if distOf(a.value, a.target) <= a.epsilon:
      a.value = a.target
      return false
    true
  of amSpring:
    let velEps = max(0.05'f32, a.epsilon * 8)
    if distOf(a.value, a.target) <= a.epsilon and
        distOf(a.vel, zeroOf[T]()) <= velEps:
      a.snapTo(a.target)
      return false
    var remaining = step
    while remaining > 0:
      let h = min(remaining, 1'f32 / 240'f32)
      let acc = addOf(scaleOf(subOf(a.target, a.value), a.stiffness),
                      scaleOf(a.vel, -a.damping))
      a.vel = addOf(a.vel, scaleOf(acc, h))
      a.value = addOf(a.value, scaleOf(a.vel, h))
      remaining -= h
    if distOf(a.value, a.target) <= a.epsilon and
        distOf(a.vel, zeroOf[T]()) <= velEps:
      a.snapTo(a.target)
      return false
    true
type ScrollSpring* = object
  ## the one scroll state machine, shared by runtime regions (filling
  ## CSS scrollers and scrollArea views) and widget ScrollPositions:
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
  s.anim = initAnimated(at, amSpring, stiffness = scrollFollowStiffness,
    damping = springDampingFor(scrollFollowStiffness, scrollFollowRatio),
    epsilon = 0.02'f32)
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
    s.anim.kick(excess * scrollKickGain * scrollResist(over))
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
    s.anim.setSpring(scrollBounceStiffness,
      springDampingFor(scrollBounceStiffness, scrollBounceRatio))
  else:
    s.anim.setSpring(scrollFollowStiffness,
      springDampingFor(scrollFollowStiffness, scrollFollowRatio))
  s.anim.setTarget(s.target)
  result = s.anim.update(dt)
  if not result:
    s.bouncing = false
