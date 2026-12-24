## call update() once per frame with dt (already speed-scaled), paint a.value.
## retargeting starts from the current value, never the old target - that's
## what makes cursor glides / hover lerps work when target changes mid-flight.
## modes: AnimMode.Tween fixed-duration via Curve, AnimMode.Damp exp smoothing (default, never
## overshoots), AnimMode.Spring oscillator (overshoots if under-damped).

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
    Tween, Damp, Spring

  Transition* = object
    ## Reusable motion settings. Durations and delays are in seconds.
    mode: AnimMode
    curve: Curve
    duration, delay, rate, rateB, stiffness, damping, epsilon: float32

  AnimationFrame* = object
    enabled*: bool
    dt*: float32 ## seconds, with playback speed applied
    timeNs*: int64
    speed*: float32 ## positive when the frame comes from a runtime clock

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
    sampled: bool
    sampledAt: int64

const
  BackS = 1.70158'f32
  C4 = 2'f32 * Pi.float32 / 3'f32
  C5 = 2'f32 * Pi.float32 / 4.5'f32

func easeOutBounce(x: float32): float32 =
  const N1 = 7.5625'f32
  const D1 = 2.75'f32
  if x < 1 / D1:
    N1 * x * x
  elif x < 2 / D1:
    let y = x - 1.5'f32 / D1
    N1 * y * y + 0.75'f32
  elif x < 2.5'f32 / D1:
    let y = x - 2.25'f32 / D1
    N1 * y * y + 0.9375'f32
  else:
    let y = x - 2.625'f32 / D1
    N1 * y * y + 0.984375'f32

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
    let s = BackS
    (s + 1) * x * x * x - s * x * x
  of EaseOutBack:
    let s = BackS
    let y = x - 1
    1 + (s + 1) * y * y * y + s * y * y
  of EaseInOutBack:
    let s = BackS * 1.525'f32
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
    else: pow(2'f32, -10 * x) * sin((x * 10 - 0.75'f32) * C4) + 1
  of EaseInElastic:
    if x == 0: 0'f32
    elif x == 1: 1'f32
    else: -pow(2'f32, 10 * x - 10) * sin((x * 10 - 10.75'f32) * C5)
  of EaseInOutElastic:
    if x == 0: 0'f32
    elif x == 1: 1'f32
    elif x < 0.5'f32:
      -pow(2'f32, 20 * x - 10) * sin((20 * x - 11.125'f32) * C5) / 2
    else:
      pow(2'f32, -20 * x + 10) * sin((20 * x - 11.125'f32) * C5) / 2 + 1

func timedProgress*(elapsed, duration: float32; curve = EaseLinear): float32 =
  ## Sample a fixed-duration curve using any consistent time unit.
  if duration <= 0: 1'f32
  else: applyCurve(curve, elapsed / duration)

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

proc initAnimated*[T](initial: T; mode: AnimMode = AnimMode.Damp;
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

func tween*(duration = 0.25'f32; curve = EaseOutCubic;
            delay = 0'f32): Transition =
  Transition(mode: AnimMode.Tween, duration: duration, curve: curve, delay: delay)

func damp*(rate = 14'f32; epsilon = 0.01'f32; rateB = 0'f32): Transition =
  Transition(mode: AnimMode.Damp, rate: rate, rateB: rateB, epsilon: epsilon)

func spring*(stiffness = 180'f32; damping = 16'f32;
             epsilon = 0.01'f32): Transition =
  Transition(mode: AnimMode.Spring, stiffness: stiffness, damping: damping,
    epsilon: epsilon)

proc initAnimated*[T](initial: T; transition: Transition): Animated[T] =
  case transition.mode
  of Tween:
    initAnimated(initial, AnimMode.Tween, curve = transition.curve,
      duration = transition.duration, delay = transition.delay)
  of Damp:
    initAnimated(initial, AnimMode.Damp, rate = transition.rate,
      rateB = transition.rateB, epsilon = transition.epsilon)
  of Spring:
    initAnimated(initial, AnimMode.Spring, stiffness = transition.stiffness,
      damping = transition.damping, epsilon = transition.epsilon)

proc setTarget*[T](a: var Animated[T]; target: T) =
  ## no-op if target unchanged, so safe to call every frame. tweens restart from current value.
  if not a.initialized:
    a.snapTo(target)
    return
  if a.target == target:
    return
  a.target = target
  if a.mode == AnimMode.Tween:
    a.fromVal = a.value
    a.elapsed = 0
    a.delayLeft = a.delay
    a.active = true

proc restart*[T](a: var Animated[T]) =
  if not a.initialized: return
  a.fromVal = a.value
  a.elapsed = 0
  a.delayLeft = a.delay
  a.active = a.mode == AnimMode.Tween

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
  if a.mode == AnimMode.Tween:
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
  if a.mode != AnimMode.Spring and a.initialized:
    a.mode = AnimMode.Spring

func springDampingFor*(stiffness, ratio: float32): float32 =
  ## damping giving damping-ratio `ratio` at `stiffness`: 1 = critical
  ## (fastest settle, no overshoot), <1 under-damped (bounces past target)
  2 * ratio * sqrt(max(stiffness, 0'f32))

func velocity*[T](a: Animated[T]): T = a.vel

func moving*[T](a: Animated[T]): bool =
  if not a.initialized: return false
  case a.mode
  of Tween:
    a.active and (a.delayLeft > 0 or a.elapsed < a.duration)
  of Damp:
    distOf(a.value, a.target) > a.epsilon
  of Spring:
    distOf(a.value, a.target) > a.epsilon or
      distOf(a.vel, zeroOf[T]()) > max(0.05'f32, a.epsilon * 8)

func settled*[T](a: Animated[T]): bool = not a.moving

proc update*[T](a: var Animated[T]; dt: float32): bool =
  ## dt already speed-scaled. clamped to 0.1s so a stall doesn't teleport. true = still moving
  if not a.initialized: return false
  let step = clamp(dt, 0'f32, 0.1'f32)
  case a.mode
  of Tween:
    if not a.active: return false
    var stepLeft = step
    if a.delayLeft > 0:
      let used = min(stepLeft, a.delayLeft)
      a.delayLeft -= used
      stepLeft -= used
    a.elapsed += stepLeft
    if a.elapsed >= a.duration:
      a.value = a.target
      a.active = false
      return false
    a.value = lerp(a.fromVal, a.target, timedProgress(a.elapsed, a.duration, a.curve))
    true
  of Damp:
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
  of Spring:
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

proc advanceTo*[T](a: var Animated[T]; target: T; frame: AnimationFrame): bool =
  ## Retarget and advance for one frame. Returns true while motion is pending.
  if not frame.enabled:
    a.snapTo(target)
    return false
  a.setTarget(target)
  a.update(frame.dt)

proc sampleTo*[T](a: var Animated[T]; target: T; frame: AnimationFrame;
                  retargeted = false): bool =
  ## Measure elapsed time from the last sample, even if other regions drew
  ## more recently. Discrete retargets start at the last drawn position.
  var tick = frame
  if retargeted:
    tick.dt = 0
  elif a.sampled and frame.speed > 0:
    tick.dt = frame.speed * (float32(frame.timeNs - a.sampledAt) / 1e9'f32)
  a.sampled = true
  a.sampledAt = frame.timeNs
  a.advanceTo(target, tick)

func fadeEnvelope*(age, remaining: float32; enter, exit: Transition): float32 =
  ## Opacity for an effect with a fixed lifetime, with independent entrance
  ## and exit tweens. Remaining time runs backwards through the exit curve.
  min(timedProgress(age, enter.duration, enter.curve),
      timedProgress(remaining, exit.duration, exit.curve))
