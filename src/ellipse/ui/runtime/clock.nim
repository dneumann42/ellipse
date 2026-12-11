import std/[monotimes, times]

type
  ClockSource* = proc(): int64 {.closure.}

  FrameClock* = object
    source*: ClockSource
    started: bool
    epoch*: int64
    wallOffset*: int64
    now*: int64
    previous*: int64
    period*: int64
    frame*: int

const
  DefaultPeriod* = 16_666_667'i64
  MaxDelta* = 250_000_000'i64

proc monotonicNs*(): int64 = getMonoTime().ticks

proc wallNs*(): int64 =
  let t = getTime()
  t.toUnix * 1_000_000_000'i64 + t.nanosecond.int64

proc read*(clock: FrameClock): int64 =
  if clock.source != nil: clock.source() else: monotonicNs()

proc start*(clock: var FrameClock) =
  if clock.started: return
  clock.started = true
  let now = clock.read()
  clock.epoch = now
  clock.now = now
  clock.previous = now
  if clock.period <= 0: clock.period = DefaultPeriod
  clock.wallOffset = if clock.source != nil: 0'i64 else: wallNs() - now

proc tick*(clock: var FrameClock) =
  clock.start()
  clock.previous = clock.now
  clock.now = max(clock.now, clock.read())
  inc clock.frame

func delta*(clock: FrameClock): int64 =
  min(clock.now - clock.previous, MaxDelta)

func boundaryAfter*(epoch, period, now: int64): int64 =
  if period <= 0: return now
  if now < epoch: return epoch
  epoch + ((now - epoch) div period + 1) * period

func gridAfter*(clock: FrameClock; period: int64; wall: bool): int64 =
  if wall: boundaryAfter(-clock.wallOffset, period, clock.now)
  else: boundaryAfter(clock.epoch, period, clock.now)
