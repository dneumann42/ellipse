import std/[os, strutils]
import ./motion

type AnimationSettings* = object
  speed: float32
  disabled, ready: bool

proc ensure(settings: var AnimationSettings) =
  if settings.ready: return
  settings.ready = true
  settings.disabled = getEnv("ELLIPSE_NO_ANIMATION") in ["1", "true", "yes", "on"]
  let raw = getEnv("ELLIPSE_ANIM_SPEED")
  if raw.len > 0:
    try:
      let speed = parseFloat(raw)
      if speed <= 0: settings.disabled = true
      else: settings.speed = clamp(speed.float32, 0.05'f32, 8'f32)
    except ValueError:
      discard

proc animationSpeed*(settings: var AnimationSettings): float32 =
  settings.ensure()
  if settings.speed > 0: settings.speed else: 1'f32

proc animationsEnabled*(settings: var AnimationSettings): bool =
  settings.ensure()
  not settings.disabled

proc setAnimationSpeed*(settings: var AnimationSettings; speed: float32) =
  settings.ensure()
  settings.disabled = speed <= 0
  if not settings.disabled:
    settings.speed = clamp(speed, 0.05'f32, 8'f32)

proc setAnimationsEnabled*(settings: var AnimationSettings; on: bool) =
  settings.ensure()
  settings.disabled = not on

proc animationFrame*(settings: var AnimationSettings; deltaNs, timeNs: int64): AnimationFrame =
  result.enabled = settings.animationsEnabled()
  result.timeNs = timeNs
  if result.enabled:
    result.speed = settings.animationSpeed()
    result.dt = result.speed * (deltaNs.float32 / 1e9'f32)
