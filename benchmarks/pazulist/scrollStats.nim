## scrollStats: smoothness statistics for pazuzu's long list.
## Continuous wheel-scroll blocks (down/up alternating) at 640x420,
## per-frame durations recorded with 16ms sleeps between settle frames
## (real 60Hz spring cadence, like tests/testMarkdownScroll).
## Reports frame-time percentiles + spring settle/overshoot per mode.
import std/[algorithm, dirs, monotimes, os, posix, sets, strutils]
import ellipse/ui/testing
import ellipse/ui/widgets

proc findExecutables(): seq[string] =
  var seen = initHashSet[string]()
  for dir in getEnv("PATH").split(PathSep):
    let dir = if dir.len == 0: "." else: dir
    if not dirExists(dir):
      continue
    for kind, path in walkDir(dir):
      if kind notin {pcFile, pcLinkToFile}:
        continue
      let path = absolutePath(path)
      if path notin seen and access(path.cstring, X_OK) == 0:
        seen.incl path
        result.add(path)

proc makeItems(n: int): seq[string] =
  let base = findExecutables()
  result = newSeqOfCap[string](n)
  for i in 0 ..< n:
    let item = base[i mod base.len]
    result.add(if i < base.len: item else: item & "#" & $i)

widget PlainList(items: seq[string]) -> WidgetNode {.Region.}:
  ## pazuzu's current shape, verbatim (sticky header + nested region)
  currentUi().gui.build:
    column(grow = 1, gap = 12'px):
      Label("PAZUZU", size = 32, height = 48)
      region(widgetId("exec/scroll")):
        column(
          gap = 12'px,
          padding = 20'px,
          overflowY = Auto,
          grow = 1,
          limits = SizeLimits(min: px(32)),
        ):
          for e in items:
            Label(e, size = 16, height = 16)

var winPos: ScrollPosition

widget WindowedList(items: seq[string]) -> WidgetNode {.Region.}:
  const Pitch = 28'f32
  let page = 380'f32
  let content = items.len.float32 * Pitch
  let viewId = widgetId("win/viewport")
  let trackId = widgetId("win/track")
  let shown = scrollWindowOffset(viewId, trackId, content, page, winPos)
  let slice = visibleItems(shown, page, Pitch, items.len)
  let win = scrollWindow(viewId, 560, page,
      vec2(0, slice.a.float32 * Pitch - shown)):
    var rows: seq[WidgetNode]
    for i in slice:
      rows.add Label(items[i], size = 16, height = Pitch)
    column(rows, gap = 0'px, width = px(560), align = AlignStart)
  let track = scrollBarNode(trackId, content, page, winPos)
  Row([win, track], id = widgetId("win/root"), gap = px(ScrollbarGap),
    align = AlignStart)

proc pct(sorted: seq[float64]; p: float): float64 =
  if sorted.len == 0: return 0
  let idx = min(sorted.len - 1, int(p * sorted.len.float64))
  sorted[idx]

when isMainModule:
  let mode = if paramCount() >= 1: paramStr(1) else: "plain"
  let rows = if paramCount() >= 2: parseInt(paramStr(2)) else: findExecutables().len
  let blocks = if paramCount() >= 3: parseInt(paramStr(3)) else: 8
  let items = makeItems(rows)
  let sim = newUiSim(proc(): WidgetNode =
    if mode == "windowed": WindowedList(items) else: PlainList(items),
    viewport = rect(0, 0, 640, 420))
  proc shownOffset(): float32 =
    if mode == "windowed": winPos.shownOffset
    else: sim.ui.gui.runtime.scrollMetrics(widgetId("exec/scroll")).offset
  proc targetOffset(): float32 =
    if mode == "windowed": winPos.offset
    else: sim.ui.gui.runtime.scrollTargetOf(widgetId("exec/scroll"))
  discard sim.idle()
  discard sim.idle()
  discard sim.idle()
  let centre = if mode == "windowed": vec2(280, 190) else: vec2(320, 210)
  var durations: seq[float64]
  var wheelDurations: seq[float64]
  var settles: seq[int]
  var overshoots: seq[float64]
  for blk in 0 ..< blocks:
    let dir = if blk mod 2 == 0: -4'f32 else: 4'f32
    for i in 0 ..< 3:
      let t0 = getMonoTime().ticks
      discard sim.frame(WidgetInput(pointer: centre, wheel: vec2(0, dir)))
      let ms = (getMonoTime().ticks - t0).float64 / 1_000_000.0
      durations.add ms
      wheelDurations.add ms
    let target = targetOffset()
    var peak = shownOffset()
    var stable = 0
    var settleFrames = 0
    for f in 1 .. 40:
      sleep(16)
      let t0 = getMonoTime().ticks
      discard sim.idle()
      let ms = (getMonoTime().ticks - t0).float64 / 1_000_000.0
      durations.add ms
      settleFrames = f
      let off = shownOffset()
      if dir < 0: peak = max(peak, off)
      else: peak = min(peak, off)
      if abs(off - target) < 0.01'f32:
        inc stable
        if stable >= 3: break
      else:
        stable = 0
    settles.add settleFrames
    overshoots.add abs(peak.float64 - target.float64)
  durations.sort()
  wheelDurations.sort()
  let mean = (proc(): float64 = (var s = 0.0; for d in durations: s += d; s / durations.len.float64))()
  let wmean = (proc(): float64 = (var s = 0.0; for d in wheelDurations: s += d; s / wheelDurations.len.float64))()
  let settleMean = (proc(): float64 = (var s = 0.0; for d in settles: s += d.float64; s / settles.len.float64))()
  let overMean = (proc(): float64 = (var s = 0.0; for d in overshoots: s += d; s / overshoots.len.float64))()
  echo mode, ",", rows, ",", durations.len, ",frames mean=", mean,
    " p50=", pct(durations, 0.50), " p95=", pct(durations, 0.95),
    " p99=", pct(durations, 0.99), " max=", durations[^1],
    " wheelMean=", wmean,
    " settleMean=", settleMean, " settleMax=", settles.max,
    " overshootMean=", overMean, " overshootMax=", overshoots.max