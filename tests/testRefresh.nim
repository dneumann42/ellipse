import std/[times, unittest]
import ellipse/ui/runtime/refresh

suite "cadence merging":
  test "zero fields take the other side, set fields take the min":
    let a = Refresh(base: Cadence(interval: 100, frames: 2))
    let b = Refresh(base: Cadence(interval: 50, frames: 0, continuous: true))
    let m = cadence(a + b)
    check m.interval == 50
    check m.frames == 2
    check m.continuous

  test "onChange is unset, everyFrame is continuous":
    check not isSet(cadence(onChange()))
    check isSet(cadence(everyFrame()))
    check not isSet(Cadence())

suite "constructors":
  test "every(Duration) stores nanoseconds":
    check cadence(every(initDuration(milliseconds = 3))).interval == 3_000_000
    check cadence(every(initDuration(seconds = 2), wall = true)).wall
    # the .milliseconds/.seconds spellings are TimeInterval, not Duration
    check cadence(every(3.milliseconds)).interval == 3_000_000

  test "every(TimeInterval) converts whole units":
    check cadence(every(initTimeInterval(seconds = 2))).interval ==
      2_000_000_000
    check cadence(every(initTimeInterval(minutes = 1))).interval ==
      60_000_000_000
    check cadence(every(initTimeInterval(days = 1))).interval ==
      86_400_000_000_000

  test "non-positive intervals are rejected":
    expect ValueError:
      discard every(0.nanoseconds)
    expect ValueError:
      discard every(initTimeInterval(months = 1))
    expect ValueError:
      discard everyFrames(0)
    expect ValueError:
      discard everyFrames(-3)

  test "everyFrames stores the stride":
    check cadence(everyFrames(4)).frames == 4
