## Animation primitives for ellipse's immediate-mode UI.
##
## Everything here is deterministic and frame-driven: advance an
## `Animated[T]` once per frame with the elapsed seconds (already
## scaled by the UI's animation speed) and paint `a.value`.
## Retargeting is always interruptible - a new target starts from the
## current value, never from the old target - which is what makes
## cursor glides and hover colour lerps feel right when the target
## changes faster than the animation settles.
##
## Three motion modes cover every lerpable value:
##
## * `amTween` - fixed-duration interpolation through a `Curve`.
## * `amDamp` - exponential smoothing (`1 - exp(-rate*dt)`),
##   frame-rate independent and asymptotic. The default for cursor
##   positions and hover colours: quick to start, soft arrival,
##   never overshoots.
## * `amSpring` - damped harmonic oscillator (semi-implicit Euler
##   with sub-steps). An under-damped spring overshoots: the little
##   bounce when a highlight lands on a new node.
##
## `T` may be float32, Vec2, Rect or Color; all four lerp
## component-wise and share the same settle/snapping behaviour.

import std/math
import bumpy, chroma, vmath

type
  Curve* = enum
    ## Easing curves for `amTween`. Input is clamped to 0..1; the
    ## output may leave that range (Back/Elastic overshoot).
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
    duration*: float32 ## tween length, seconds
    delay*: float32    ## tween delay, seconds
    rate*: float32     ## damp rate (1/s); higher follows faster
    rateB*: float32    ## Vec2 damp: second-axis rate when > 0 (else = rate)
    stiffness*: float32 ## spring constant k
    damping*: float32   ## spring damping c (critically damped: 2*sqrt(k))
    epsilon*: float32   ## settle distance, in value units
    initialized*: bool
    fromVal: T
    elapsed: float32
    delayLeft: float32
    active: bool
    vel: T

# ---------------------------------------------------------------- curves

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
  ## Evaluate `curve` at `t` (clamped to 0..1).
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

# ------------------------------------------------------------------ lerp

func lerp*(a, b: float32; t: float32): float32 {.inline.} =
  a + (b - a) * t

func lerp*(a, b: Vec2; t: float32): Vec2 {.inline.} =
  a + (b - a) * t

func lerp*(a, b: Rect; t: float32): Rect {.inline.} =
  rect(lerp(a.x, b.x, t), lerp(a.y, b.y, t),
       lerp(a.w, b.w, t), lerp(a.h, b.h, t))

func lerp*(a, b: Color; t: float32): Color {.inline.} =
  ## Component-wise colour lerp; channels clamp to 0..1 so overshooting
  ## curves (Back) cannot push a colour out of gamut.
  color(clamp(lerp(a.r, b.r, t), 0'f32, 1'f32),
        clamp(lerp(a.g, b.g, t), 0'f32, 1'f32),
        clamp(lerp(a.b, b.b, t), 0'f32, 1'f32),
        clamp(lerp(a.a, b.a, t), 0'f32, 1'f32))

func withAlpha*(c: Color; alpha: float32): Color {.inline.} =
  ## `c` with its alpha scaled by `alpha` (the fade helper).
  color(c.r, c.g, c.b, clamp(c.a * alpha, 0'f32, 1'f32))

# -------------------------------------------------------- component math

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
  ## Largest component difference (the settle metric).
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

# ------------------------------------------------------------------ state

proc initAnimated*[T](initial: T; mode: AnimMode = amDamp;
                      curve: Curve = EaseOutCubic;
                      duration = 0.25'f32; delay = 0'f32;
                      rate = 14'f32; stiffness = 180'f32;
                      damping = 16'f32; epsilon = 0.01'f32;
                      rateB = 0'f32): Animated[T] =
  ## An animation resting at `initial`. Defaults suit cursors and
  ## hover colours; pass `amSpring` with a low damping for bounce.
  result = Animated[T](value: initial, target: initial, mode: mode,
    curve: curve, duration: max(duration, 0.001'f32),
    delay: max(delay, 0'f32), rate: max(rate, 0.01'f32),
    rateB: max(rateB, 0'f32),
    stiffness: max(stiffness, 0.001'f32), damping: max(damping, 0'f32),
    epsilon: max(epsilon, 0.0001'f32), initialized: true)
  result.elapsed = result.duration
  result.fromVal = initial

proc setTarget*[T](a: var Animated[T]; target: T) =
  ## Aim at a new target. Tweens restart from the *current* value;
  ## retargeting to the target already in flight is a no-op, so
  ## callers may call this every frame with the current goal.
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
  ## Restart a tween toward its target from the current value.
  if not a.initialized: return
  a.fromVal = a.value
  a.elapsed = 0
  a.delayLeft = a.delay
  a.active = a.mode == amTween

proc snapTo*[T](a: var Animated[T]; v: T) =
  ## Jump straight to `v` (and aim there): no motion, no overshoot.
  a.value = v
  a.target = v
  a.fromVal = v
  a.vel = zeroOf[T]()
  a.elapsed = a.duration
  a.delayLeft = 0
  a.active = false
  a.initialized = true

proc snapValue*[T](a: var Animated[T]; v: T) =
  ## Teleport the value but keep the target: a spring (or tween)
  ## then travels back, which is the bounce/pulse kick. Velocity
  ## resets, so the return starts from rest at the kicked value.
  a.value = v
  a.fromVal = v
  a.vel = zeroOf[T]()
  if a.mode == amTween:
    a.elapsed = 0
    a.delayLeft = a.delay
    a.active = true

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
  ## Advance by `dt` seconds (already speed-scaled by the caller;
  ## values above 0.1s are clamped so a stall cannot teleport).
  ## Returns true while still moving - the caller keeps painting.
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