## pazulist bench: pazuzu's own workload (PATH executables as Labels in a
## filling column) driven headlessly through UiSim frames. Each iteration
## is one torture step: a 2px viewport width change (forces relayout of
## the whole tree) + a wheel frame + two settle frames, i.e. the frames
## a user pays while scrolling/resizing a long list. `windowed` is the
## control: same items through visibleItems windowing (docs/scroll-views.md).
import std/[dirs, monotimes, os, posix, sets, strutils]
import ellipse/ui/testing
import ellipse/ui/widgets

proc findExecutables(): seq[string] =
  ## copied from pazuzu/src/pazuzu.nim (same algorithm, same order)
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
  ## pazuzu's exact post-fix shape
  currentUi().gui.build:
    column(gap = 12'px, padding = 20'px, overflowY = Auto, grow = 1,
      limits = SizeLimits(min: px(32))):
      Label("PAZUZU", size = 32, height = 48)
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

when isMainModule:
  let mode = if paramCount() >= 1: paramStr(1) else: "plain"
  let rows = if paramCount() >= 2: parseInt(paramStr(2)) else: findExecutables().len
  let iters = if paramCount() >= 3: parseInt(paramStr(3)) else: 30
  let items = makeItems(rows)
  let sim = newUiSim(proc(): WidgetNode =
    if mode == "windowed": WindowedList(items) else: PlainList(items),
    viewport = rect(0, 0, 640, 420))
  discard sim.idle()
  discard sim.idle()
  discard sim.idle()
  let t0 = getMonoTime()
  var frames = 0
  for it in 0 ..< iters:
    sim.viewport = rect(0, 0, if it mod 2 == 0: 640 else: 642, 420)
    let dir = if (it div 10) mod 2 == 0: -4'f32 else: 4'f32
    discard sim.frame(WidgetInput(pointer: vec2(320, 210), wheel: vec2(0, dir)))
    discard sim.idle()
    discard sim.idle()
    frames += 3
  let elapsedMs = (getMonoTime().ticks - t0.ticks).float64 / 1_000_000.0
  echo mode, ",", rows, ",", iters, ",", frames, ",", elapsedMs, ",",
    elapsedMs / frames.float64