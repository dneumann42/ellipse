import std/times

type
  Cadence* = object
    interval*: int64
    frames*: int
    continuous*: bool
    wall*: bool

  Refresh* = object
    base*: Cadence

func isSet*(cadence: Cadence): bool =
  cadence.interval > 0 or cadence.frames > 0 or cadence.continuous

func merge(a, b: Cadence): Cadence =
  result.continuous = a.continuous or b.continuous
  result.wall = a.wall or b.wall
  result.interval = if a.interval == 0: b.interval
                    elif b.interval == 0: a.interval
                    else: min(a.interval, b.interval)
  result.frames = if a.frames == 0: b.frames
                  elif b.frames == 0: a.frames
                  else: min(a.frames, b.frames)

func `+`*(a, b: Refresh): Refresh = Refresh(base: merge(a.base, b.base))

func onChange*(): Refresh = Refresh()

func nanoseconds(interval: TimeInterval): int64 =
  if interval.months != 0 or interval.years != 0:
    raise newException(ValueError, "refresh intervals must not use months or years")
  interval.nanoseconds.int64 + interval.microseconds.int64 * 1_000 +
    interval.milliseconds.int64 * 1_000_000 + interval.seconds.int64 * 1_000_000_000 +
    interval.minutes.int64 * 60_000_000_000 + interval.hours.int64 * 3_600_000_000_000 +
    (interval.days.int64 + interval.weeks.int64 * 7) * 86_400_000_000_000

func every*(interval: Duration; wall = false): Refresh =
  let ns = interval.inNanoseconds
  if ns <= 0:
    raise newException(ValueError, "refresh intervals must be positive")
  Refresh(base: Cadence(interval: ns, wall: wall))

func every*(interval: TimeInterval; wall = false): Refresh =
  # interval.nanoseconds is only the sub-second residue - converter, or
  # every(2.seconds) sees 0 and raises
  every(initDuration(nanoseconds = nanoseconds(interval)), wall)

func everyFrames*(frames: int): Refresh =
  if frames <= 0:
    raise newException(ValueError, "frame strides must be positive")
  Refresh(base: Cadence(frames: frames))

func everyFrame*(): Refresh = Refresh(base: Cadence(continuous: true))

func cadence*(policy: Refresh): Cadence = policy.base
