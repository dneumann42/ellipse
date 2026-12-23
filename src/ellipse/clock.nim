## Fixed-timestep clock for simulation loops: callers feed it
## elapsed seconds (dtSince, between frames) or synthetic
## durations (tests, replays) and it hands back how many fixed
## steps to simulate this frame, with a spiral-of-death guard
## (accumulator resets when the step cap is hit).
import std/monotimes

type
  FixedClock* = object
    frame*: int
    accumulator*: float32
    lastTickNs*: int64

proc reset*(clock: var FixedClock) =
  clock.frame = 0
  clock.accumulator = 0
  clock.lastTickNs = 0

proc dtSince*(clock: var FixedClock; nowNs: int64;
              fallback = 0.0'f32; maxDt = 0.25'f32): float32 =
  ## Seconds since the previous dtSince call, clamped to
  ## [0, maxDt]. The first call (lastTickNs == 0) stamps the
  ## clock and returns fallback.
  if clock.lastTickNs == 0:
    clock.lastTickNs = nowNs
    return fallback
  let dt = float32(nowNs - clock.lastTickNs) / 1_000_000_000.0'f32
  clock.lastTickNs = nowNs
  result = clamp(dt, 0.0'f32, maxDt)

proc advanceBySeconds*(clock: var FixedClock; dt: float32;
                       stepDt: float32; maxSteps = 5;
                       maxFrameTime = 0.25'f32): int =
  ## Accumulates dt (capped at maxFrameTime) and returns the
  ## number of fixed steps of stepDt to simulate now. When
  ## the cap is hit the accumulator resets instead of
  ## spiralling. frame counts advance calls, not steps.
  clock.accumulator += min(max(dt, 0.0'f32), maxFrameTime)
  while clock.accumulator >= stepDt and result < maxSteps:
    clock.accumulator -= stepDt
    inc result
  if result >= maxSteps:
    clock.accumulator = 0
  inc clock.frame

proc advance*(clock: var FixedClock; nowNs: int64; stepDt: float32;
              fallback = 0.0'f32; maxSteps = 5;
              maxFrameTime = 0.25'f32): int =
  ## dtSince + advanceBySeconds in one call.
  result = clock.advanceBySeconds(
    clock.dtSince(nowNs, fallback, maxFrameTime),
    stepDt, maxSteps, maxFrameTime)
