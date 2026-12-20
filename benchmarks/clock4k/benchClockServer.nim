import std/[strformat, times]
import ellipse/applications
import ellipse/streaming/serverPlugin
import ellipse/ui/widgets

proc clockText(): string =
  let t = now()
  fmt"{t.hour:02}:{t.minute:02}:{t.second:02}.{t.nanosecond div 1_000_000:03}"

widget ClockFace() -> WidgetNode {.Region.}:
  let vw = currentUi().viewport().w
  let size = clamp(vw / 16, 40'f32, 260'f32)
  island(widgetId("bench-clock/clock"), every(initDuration(milliseconds = 1))):
    Label(clockText(), size = size, height = size + 32)

plugin BenchClock:
  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.build:
      column([
        Label("ELLIPSE STREAM BENCH - 4K CLOCK", size = 24, muted = true, height = 36),
        ClockFace(),
        Label("1 ms tick - headless - unix socket", size = 18, muted = true, height = 28)
      ], gap = 24'px, padding = 48'px, align = AlignCenter)

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "ellipse-bench-clock4k", title: "Ellipse Bench Clock 4K",
    size: vec2(3840, 2160)))
