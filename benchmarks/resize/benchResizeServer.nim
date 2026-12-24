import std/[algorithm, math, monotimes, os, osproc, strformat, strutils, times]
import chroma
import sdl3
import ellipse/applications
import ellipse/ui/widgets

# Resize benchmark server: deliberately complex, constraint-heavy UI.
# Plain section procs build through gui.build on every root frame, so a
# viewport change re-executes the whole tree construction and hands the
# layout solver ~700 nodes with mixed grow/shrink/limits/fractions,
# a virtualised table, scroll panels and deep nesting. Leaf widgets
# (Button, Slider, TableCell, ...) are Regions internally, exactly as
# in a windowed app.

var searchText = ""
var sliderValues: array[32, float]
var tableScrollX, tableScrollY, panelScroll: ScrollPosition
var tableRows: seq[seq[string]]

const ColTitles = ["Service", "Region", "Instances", "CPU %", "Memory MB", "Uptime d"]
const ColWidths = [260'f32, 170, 140, 150, 120, 110]

proc makeRows(): seq[seq[string]] =
  let regions = ["eu-west", "us-east", "ap-south", "eu-central", "sa-east"]
  for i in 0 ..< 240:
    result.add @[
      "service-" & $i & "-worker",
      regions[i mod regions.len],
      $(1 + (i * 37) mod 64),
      $(i * 13 mod 97) & "." & $(i * 7 mod 10),
      $(128 + (i * 53) mod 4096),
      $(i mod 365) & "d"]

tableRows = makeRows()
for i in 0 ..< sliderValues.len:
  sliderValues[i] = 0.15 + 0.7 * float((i * 29) mod 10) / 10.0

proc clockText(): string =
  let t = now()
  fmt"{t.hour:02}:{t.minute:02}:{t.second:02}"

widget LiveSize() -> WidgetNode {.Region.}:
  let view = currentUi().viewport()
  island(widgetId("resize/live-size"), every(initDuration(milliseconds = 250))):
    Label(fmt"{int(view.w)}x{int(view.h)}", size = 15, muted = true)

proc plainHeaderCell(id: WidgetId; title: string; width: var float32;
                     leading: TableAdornerBody = nil;
                     trailing: TableAdornerBody = nil;
                     shift = 0'f32): WidgetNode =
  TableHeaderCell(id, title, width, sortable = false,
                  leading = leading, trailing = trailing, shift = shift)

proc chip(i: int; w, h: float32; salt = "x"): WidgetNode =
  let th = currentUi().theme
  let ink = if i mod 3 == 0: th.accent elif i mod 3 == 1: th.field else: th.panel
  result = currentUi().gui.build:
    box(widgetId("resize/chip/" & salt & "/" & $i), width = px(w), height = px(h)):
      fill(ink)
      textPaint($i, 12, th.text)

proc titleBar(): WidgetNode =
  result = currentUi().gui.build:
    row([
      chip(0, 34, 34, "title"),
      Label("ELLIPSE RESIZE BENCH", size = 22, height = 34),
      TextField(widgetId("resize/search"), searchText, "Search services...", width = 260),
      Badge("constraint torture"),
      LiveSize()
    ], gap = 12'px, padding = 10'px, align = AlignCenter,
       width = containerFraction(1.0))

proc sideNav(): WidgetNode =
  let view = currentUi().viewport()
  let w = clamp(view.w * 0.14'f32, 150'f32, 340'f32)
  var items: seq[WidgetNode]
  for i in 0 ..< 22:
    items.add Button(widgetId("resize/nav" & $i), "Nav item " & $i & "  (" & $(i * 7) & ")",
                     selected = i == 3)
  items.add Label("", height = 6)
  let panelItems: seq[string] = @[
    "alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta",
    "iota", "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi"]
  let visible = clamp(int(view.h / 30), 3, 12)
  items.add ScrollPanel("resize/navpanel", panelItems, panelScroll, visible = visible)
  items.add Label("user@example.com", size = 13, muted = true)
  result = currentUi().gui.build:
    column(items, gap = 6'px, padding = 10'px, width = px(w),
           overflowY = OverflowMode.Auto).withSizing(shrink = 1,
             limits = SizeLimits(min: px(140), max: px(360)))

proc toolbarRow(): WidgetNode =
  result = currentUi().gui.build:
    row([
      Button(widgetId("resize/tb-new"), "New"),
      Button(widgetId("resize/tb-open"), "Open"),
      Button(widgetId("resize/tb-save"), "Save", selected = true),
      Slider(widgetId("resize/tb-zoom"), "resize/tb-zoom", sliderValues[0],
             0.0, 1.0, 0.05, width = px(120)).withSizing(grow = 1,
               limits = SizeLimits(min: px(60), max: px(420))),
      Badge("3 filters"),
      Button(widgetId("resize/tb-run"), "Run")
    ], gap = 10'px, align = AlignCenter, justify = SpaceBetween,
       width = containerFraction(1.0))

proc statRow(): WidgetNode =
  let stats = [("Services", "240", "+12 today"), ("CPU", "63%", "p95 latency"),
               ("Memory", "1.9 GB", "heap"), ("Errors", "0", "last 24 h")]
  var cards: seq[WidgetNode]
  for s in stats:
    cards.add StatCard(s[0], s[1], s[2])
  result = currentUi().gui.build:
    row(cards, gap = 12'px, width = containerFraction(1.0))

proc flexTorture(): WidgetNode =
  var chips: seq[WidgetNode]
  for i in 0 ..< 16:
    let grow = float32(i mod 4)
    let node = chip(i, 40 + float32(i * 11 mod 90), 30, "flex")
    chips.add node.withSizing(grow = grow,
      shrink = (if i mod 3 == 0: 0'f32 else: 1'f32),
      limits = SizeLimits(
        min: (if i mod 2 == 0: px(24) else: px(0)),
        max: (if i mod 4 == 0: px(180) else: px(100000))))
  result = currentUi().gui.build:
    column([
      Label("Flex distribution: mixed grow/shrink/min/max, justify flips",
            size = 14, muted = true),
      row(chips, gap = 6'px, width = containerFraction(1.0),
          justify = (if int(currentUi().viewport().w) mod 2 == 0: SpaceBetween else: JustifyStart))
    ], gap = 8'px, width = containerFraction(1.0))

proc cardGrid(): WidgetNode =
  var rows: seq[WidgetNode]
  for r in 0 ..< 3:
    var cards: seq[WidgetNode]
    for c in 0 ..< 3:
      let idx = r * 3 + c
      let body = currentUi().gui.build:
        column([
          Label("Card " & $idx & " summary text that is deliberately long enough to overflow narrow columns",
                size = 13, muted = true),
          row([
            Badge("a" & $idx),
            Badge("b" & $(idx * 3)),
            Label($((idx + 1) * 17) & " units", size = 13)
          ], gap = 6'px)
        ], gap = 6'px)
      cards.add Card("Service " & $idx, body).withSizing(grow = 1,
        limits = SizeLimits(min: px(180), max: px(100000)))
    rows.add row(cards, gap = 12'px, width = containerFraction(1.0))
  result = currentUi().gui.build:
    column(rows, gap = 12'px, width = containerFraction(1.0))

proc dataTable(): WidgetNode =
  let view = currentUi().viewport()
  let headBody: TableHeaderBody =
    proc(col: int; shift, width: float32): WidgetNode {.closure.} =
      var w = width
      result = plainHeaderCell(childId("resize/table", "h" & $col),
                               ColTitles[col], w, shift = shift)
  let cellBody: TableCellBody =
    proc(row, col: int; shift, width: float32): WidgetNode {.closure.} =
      let text = if col < tableRows[row].len: tableRows[row][col] else: ""
      result = TableCell(width, text, shift = shift,
                         align = (if col == 5: TableTextAlign.Right else: TableTextAlign.Left))
  let viewportW = clamp(view.w * 0.55'f32, 300'f32, 1700'f32)
  let visibleRows = clamp(int(view.h / 35), 3, 24)
  var widths: seq[float32]
  for w in ColWidths: widths.add w
  result = currentUi().gui.build:
    column([
      Label("Services table (240 rows, windowed; viewport drives windowing)",
            size = 14, muted = true),
      Table("resize/table", widths, tableRows.len, tableScrollX, tableScrollY,
            selected = 3, viewportWidth = viewportW,
            visibleRows = visibleRows, headerCell = headBody, cell = cellBody)
    ], gap = 8'px, width = containerFraction(1.0))

proc tortureRows(): WidgetNode =
  var rows: seq[WidgetNode]
  for i in 0 ..< 24:
    let slider = Slider(widgetId("resize/row" & $i), "resize/row" & $i,
                        sliderValues[i + 1], 0.0, 1.0, 0.05,
                        width = px(100)).withSizing(grow = 1,
                          limits = SizeLimits(min: px(40), max: px(520)))
    rows.add row([
      Label("row-" & $i, size = 13).withSizing(shrink = 1,
        limits = SizeLimits(min: px(40), max: px(200))),
      slider,
      Badge($(i * 3 mod 17) & "x"),
      Button(widgetId("resize/rowbtn" & $i), "Act " & $i)
    ], gap = 8'px, align = AlignCenter,
       justify = (if i mod 3 == 0: SpaceBetween elif i mod 3 == 1: SpaceAround else: JustifyStart),
       width = containerFraction(1.0))
  result = currentUi().gui.build:
    column(rows, gap = 5'px, width = containerFraction(1.0), overflowY = OverflowMode.Auto)

proc nest(depth: int; seed: int): WidgetNode =
  if depth <= 0:
    result = currentUi().gui.build:
      row([
        chip(seed, 54, 24, "nest"),
        Label("leaf " & $seed, size = 12, muted = true).withSizing(grow = 1)
      ], gap = 6'px, width = containerFraction(1.0))
    return
  let left = nest(depth - 1, seed * 2)
  let right = nest(depth - 1, seed * 2 + 1)
  result = currentUi().gui.build:
    column([
      Label("nest " & $seed & " depth " & $depth, size = 12, muted = true),
      row([left.withSizing(grow = 1, limits = SizeLimits(min: px(0))),
           right.withSizing(grow = 2, limits = SizeLimits(min: px(0)))],
          gap = 8'px, width = containerFraction(1.0))
    ], gap = 4'px, padding = 6'px, width = containerFraction(1.0))

proc paragraph(): WidgetNode =
  let th = currentUi().theme
  let view = currentUi().viewport()
  let text = "The layout solver must redistribute this paragraph, the flex rows above, the card grid, the windowed table and both scroll regions every time the viewport changes size, under grow and shrink pressure with per-item minimum and maximum limits, at every step of the resize sequence."
  var lines = @[text]
  let font = currentUi().font
  let maxW = clamp(view.w * 0.6'f32, 200'f32, 1400'f32)
  if font != nil:
    lines = wrapTipText(font, text, 14'f32, maxW)
  var nodes: seq[WidgetNode]
  for line in lines:
    nodes.add Label(line, size = 14)
  discard th
  result = currentUi().gui.build:
    column(nodes, gap = 2'px, width = containerFraction(1.0))

proc inspector(): WidgetNode =
  let view = currentUi().viewport()
  let w = clamp(view.w * 0.16'f32, 220'f32, 420'f32)
  var fields: seq[WidgetNode]
  for i in 0 ..< 8:
    fields.add Labeled("Field " & $i,
      Slider(widgetId("resize/insp" & $i), "resize/insp" & $i,
             sliderValues[16 + i], 0.0, 100.0, 1.0, width = px(140)))
  fields.add Label("Swatches", size = 14, muted = true)
  for r in 0 ..< 4:
    var sw: seq[WidgetNode]
    for c in 0 ..< 8:
      sw.add chip(r * 8 + c, 26, 22, "swatch")
    fields.add row(sw, gap = 4'px)
  fields.add Label("Detail text that keeps going and going so the inspector column must scroll when the window gets short", size = 13, muted = true)
  fields.add Button(widgetId("resize/insp-apply"), "Apply")
  fields.add Button(widgetId("resize/insp-reset"), "Reset")
  result = currentUi().gui.build:
    column(fields, gap = 10'px, padding = 12'px, width = px(w),
           overflowY = OverflowMode.Auto).withSizing(shrink = 1,
             limits = SizeLimits(min: px(200), max: px(440)))

proc centerCol(): WidgetNode =
  result = currentUi().gui.build:
    column([
      toolbarRow(),
      statRow(),
      flexTorture(),
      cardGrid(),
      dataTable(),
      tortureRows(),
      nest(5, 1),
      paragraph()
    ], gap = 14'px, padding = 4'px,
       width = containerFraction(1.0), overflowY = OverflowMode.Auto
    ).withSizing(grow = 1, limits = SizeLimits(min: px(0)))

proc statusBar(): WidgetNode =
  result = currentUi().gui.build:
    row([
      Label("ready", size = 13, muted = true),
      chip(3, 90, 18, "status").withSizing(grow = 1, limits = SizeLimits(min: px(30), max: px(600))),
      Label(clockText(), size = 13, muted = true),
      Badge("headless stream"),
      Badge("resize torture")
    ], gap = 10'px, align = AlignCenter, padding = 8'px,
       width = containerFraction(1.0))

plugin ResizeBench:
  proc buildUi(ui: var WidgetUi, root: var WidgetNode) =
    root = ui.build:
      column([
        titleBar(),
        row([
          sideNav(),
          centerCol(),
          inspector()
        ], gap = 10'px, padding = 10'px,
           width = containerFraction(1.0), height = containerFraction(1.0)
        ).withSizing(grow = 1, limits = SizeLimits(min: px(0))),
        statusBar()
      ], gap = 8'px, padding = 12'px, overflow = OverflowMode.Clip,
         width = containerFraction(1.0), height = containerFraction(1.0))


# --- Resize driver -----------------------------------------------------
# In-process driver plugin: per step it calls SDL setWindowSize on the
# real (headless-sway) window. The compositor answers with real
# EVENT_WINDOW_RESIZED / EVENT_WINDOW_PIXEL_SIZE_CHANGED, the GUI
# plugin reallocates its canvas (ensureGuiCanvas), damages and
# repaints everything, presents at the new drawable size. This plugin
# timestamps: send -> drawable size observed at target (canvas regen
# ready) and send -> first presented frame at the new size.

const DrvCsvHeader = "timestamp_utc,git_sha,git_dirty,host,bench,width,height,scale,duration_s,tick_ms,frames,fps,interval_mean_ms,interval_p50_ms,interval_p95_ms,interval_p99_ms,interval_max_ms,decode_mean_ms,decode_p95_ms,decode_max_ms,wire_bytes,wire_megabytes_per_sec,pixels_received,rects_received,raw_frames,rle_frames,seq_first,seq_last,seq_gaps,config_count,canvas_w,canvas_h,events_hello,events_configure,events_cursor,events_bye,events_editor_state,sent_hello,sent_viewport,sent_focus,sent_ack,sent_quit,perf,resizes,resize_configure_mean_ms,resize_configure_p95_ms,resize_first_frame_mean_ms,resize_first_frame_p95_ms,resize_first_frame_max_ms"
const DrvStepsHeader = "timestamp_utc,step,from_w,from_h,to_w,to_h,configure_ms,first_frame_ms,hold_ms,frames_in_hold,bytes_in_hold,pixels_in_hold,decode_mean_ms,seq_gaps_in_hold"

type
  DrvState = enum
    Warmup, AwaitConfigure, AwaitFirstFrame, Hold, Done

  StepStat = object
    fromW, fromH, toW, toH: int
    configureMs, firstFrameMs: float64
    framesInHold, pixelsInHold: int64

var
  drvCsvPath = ""
  drvStepsPath = ""
  drvEventsPath = ""
  drvSequenceName = "full"
  drvHoldMs = 400
  drvPerf = 0
  drvGitSha = "unknown"
  drvGitDirty = 0
  drvHost = ""
  drvInitialW = 3840
  drvInitialH = 2160
  drvSteps: seq[tuple[w, h: int]]
  drvState = Warmup
  drvStepIdx = 0
  drvTargetW = 0
  drvTargetH = 0
  drvTSendNs: int64
  drvConfigureMs = -1.0
  drvFirstFrameMs = -1.0
  drvFallbackTried = false
  drvHoldUntilNs: int64
  drvHoldFrames0: int64
  drvHoldPixels0: int64
  drvFramesDrawn: int64
  drvDrawTimes: seq[int64]
  drvLastDrawNs: int64
  drvLastDrawW = -1
  drvLastDrawH = -1
  drvPresentedPixels: int64
  drvConfigTransitions: int
  drvMeasureStartNs: int64
  drvFirstSeq: int64
  drvTimestamp = ""
  drvConfigureLatencies: seq[float64]
  drvFirstFrameLatencies: seq[float64]
  drvStepStats: seq[StepStat]
  drvEvents: File
  drvEventsOpen = false
  drvStepsFile: File
  drvStepsOpen = false
  drvStartNs: int64
  drvExitCode = 0

proc drvNowNs(): int64 {.inline.} =
  getMonoTime().ticks

proc drvClean(s: string): string =
  result = s
  for i in 0 ..< result.len:
    if result[i] in {',', ' ', '\t', '\n', '\r'}:
      result[i] = '_'

proc drvLog(dir, kind, detail: string) =
  if not drvEventsOpen: return
  let ms = float64(drvNowNs() - drvStartNs) / 1e6
  drvEvents.writeLine(fmt"{ms:.3f},{dir},{kind},{drvClean(detail)}")
  flushFile(drvEvents)

proc drvPercentileMs(sortedNs: seq[int64]; q: float): float64 =
  if sortedNs.len == 0: return 0.0
  let idx = clamp(int(ceil(q * float64(sortedNs.len))) - 1, 0, sortedNs.len - 1)
  float64(sortedNs[idx]) / 1e6

proc drvMeanMs(values: seq[int64]): float64 =
  if values.len == 0: return 0.0
  var total: int64 = 0
  for v in values: total += v
  float64(total) / float64(values.len) / 1e6

proc drvPercentileF(values: seq[float64]; q: float): float64 =
  if values.len == 0: return 0.0
  var sorted = values
  sorted.sort()
  let idx = clamp(int(ceil(q * float64(sorted.len))) - 1, 0, sorted.len - 1)
  sorted[idx]

proc drvMeanF(values: seq[float64]): float64 =
  if values.len == 0: return 0.0
  var total = 0.0
  for v in values: total += v
  total / float64(values.len)

proc drvCloseFiles() =
  if drvEventsOpen:
    close(drvEvents)
    drvEventsOpen = false
  if drvStepsOpen:
    close(drvStepsFile)
    drvStepsOpen = false

proc drvFail(app: var Application; msg: string) =
  stderr.writeLine("benchResize: ", msg)
  drvLog("local", "measure_failed", msg)
  drvCloseFiles()
  drvExitCode = 1
  drvState = Done
  app.stop()

proc drvFinish(app: var Application) =
  let endNs = drvNowNs()
  let measuredNs = max(1'i64, endNs - drvMeasureStartNs)
  let measuredS = float64(measuredNs) / 1e9
  var intervals: seq[int64]
  for i in 1 ..< drvDrawTimes.len:
    intervals.add drvDrawTimes[i] - drvDrawTimes[i - 1]
  if intervals.len < 2:
    drvFail(app, "too few frames measured; refusing to append a row")
    return
  var sortedIntervals = intervals
  sortedIntervals.sort()
  let frames = int64(drvDrawTimes.len)
  let fps = float64(frames) / measuredS
  let resizes = drvStepStats.len
  let row = join([
    drvTimestamp,
    drvClean(drvGitSha),
    $drvGitDirty,
    drvClean(if drvHost.len > 0: drvHost else: getEnv("HOSTNAME", "unknown")),
    "resize",
    $drvInitialW,
    $drvInitialH,
    "1.00",
    fmt"{measuredS:.3f}",
    "250",
    $frames,
    fmt"{fps:.2f}",
    fmt"{drvMeanMs(intervals):.3f}",
    fmt"{drvPercentileMs(sortedIntervals, 0.50):.3f}",
    fmt"{drvPercentileMs(sortedIntervals, 0.95):.3f}",
    fmt"{drvPercentileMs(sortedIntervals, 0.99):.3f}",
    fmt"{float64(sortedIntervals[^1]) / 1e6:.3f}",
    "0.000",
    "0.000",
    "0.000",
    "0",
    "0.000",
    $drvPresentedPixels,
    $frames,
    "0",
    "0",
    $drvFirstSeq,
    $drvFramesDrawn,
    "0",
    $drvConfigTransitions,
    $drvLastDrawW,
    $drvLastDrawH,
    "0",
    $resizes,
    "0",
    "0",
    "0",
    "0",
    "0",
    "0",
    "0",
    "0",
    $drvPerf,
    $resizes,
    fmt"{drvMeanF(drvConfigureLatencies):.3f}",
    fmt"{drvPercentileF(drvConfigureLatencies, 0.95):.3f}",
    fmt"{drvMeanF(drvFirstFrameLatencies):.3f}",
    fmt"{drvPercentileF(drvFirstFrameLatencies, 0.95):.3f}",
    fmt"{drvPercentileF(drvFirstFrameLatencies, 1.0):.3f}"
  ], ",")
  if drvCsvPath.len > 0:
    let needsHeader = not fileExists(drvCsvPath) or getFileSize(drvCsvPath) == 0
    let parent = parentDir(drvCsvPath)
    if parent.len > 0:
      createDir(parent)
    var f = open(drvCsvPath, fmAppend)
    if needsHeader:
      f.writeLine(DrvCsvHeader)
    f.writeLine(row)
    close(f)
  drvLog("local", "measure_end", fmt"steps={resizes} frames={frames}")
  stdout.writeLine(fmt"benchResize: {frames} presents in {measuredS:.3f}s = {fps:.2f} fps, {resizes} resizes, configure mean/p95 {drvMeanF(drvConfigureLatencies):.1f}/{drvPercentileF(drvConfigureLatencies, 0.95):.1f} ms, first-frame mean/p95/max {drvMeanF(drvFirstFrameLatencies):.1f}/{drvPercentileF(drvFirstFrameLatencies, 0.95):.1f}/{drvPercentileF(drvFirstFrameLatencies, 1.0):.1f} ms, canvas transitions {drvConfigTransitions}")
  flushFile(stdout)
  drvCloseFiles()
  drvState = Done
  app.stop()

proc drvDoResize(app: Application; w, h: int) =
  drvTargetW = w
  drvTargetH = h
  drvConfigureMs = -1.0
  drvFirstFrameMs = -1.0
  drvFallbackTried = false
  drvTSendNs = drvNowNs()
  let rc = setWindowSize(app.window, cint(w), cint(h))
  drvLog("out", "SDL_SET_WINDOW_SIZE", fmt"{w}x{h} rc={rc}")
  drvState = AwaitConfigure

plugin ResizeDriver:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: -90.} =
    drvStartNs = drvNowNs()
    var i = 1
    while i <= paramCount():
      let arg = paramStr(i)
      case arg
      of "--csv":
        if i + 1 <= paramCount(): drvCsvPath = paramStr(i + 1); inc i
      of "--steps-out":
        if i + 1 <= paramCount(): drvStepsPath = paramStr(i + 1); inc i
      of "--events":
        if i + 1 <= paramCount(): drvEventsPath = paramStr(i + 1); inc i
      of "--sequence":
        if i + 1 <= paramCount(): drvSequenceName = paramStr(i + 1); inc i
      of "--hold-ms":
        if i + 1 <= paramCount(): drvHoldMs = parseInt(paramStr(i + 1)); inc i
      of "--perf":
        if i + 1 <= paramCount(): drvPerf = parseInt(paramStr(i + 1)); inc i
      of "--git-sha":
        if i + 1 <= paramCount(): drvGitSha = paramStr(i + 1); inc i
      of "--git-dirty":
        if i + 1 <= paramCount(): drvGitDirty = parseInt(paramStr(i + 1)); inc i
      of "--host":
        if i + 1 <= paramCount(): drvHost = paramStr(i + 1); inc i
      of "--width":
        if i + 1 <= paramCount(): drvInitialW = parseInt(paramStr(i + 1)); inc i
      of "--height":
        if i + 1 <= paramCount(): drvInitialH = parseInt(paramStr(i + 1)); inc i
      else:
        discard
      inc i
    drvSteps =
      if drvSequenceName == "smoke":
        @[(w: 320, h: 240), (w: 800, h: 600), (w: 640, h: 480)]
      else:
        @[(w: 2560, h: 1440), (w: 1920, h: 1080), (w: 1280, h: 720),
          (w: 800, h: 600), (w: 3840, h: 2160), (w: 320, h: 240),
          (w: 640, h: 480), (w: 1024, h: 768), (w: 3440, h: 1440),
          (w: 1920, h: 1080), (w: 1080, h: 1920), (w: 3840, h: 2160)]
    if drvEventsPath.len > 0:
      let parent = parentDir(drvEventsPath)
      if parent.len > 0: createDir(parent)
      drvEvents = open(drvEventsPath, fmWrite)
      drvEventsOpen = true
      drvEvents.writeLine("t_ms,direction,kind,detail")
      flushFile(drvEvents)
    if drvStepsPath.len > 0:
      let parent = parentDir(drvStepsPath)
      if parent.len > 0: createDir(parent)
      drvStepsFile = open(drvStepsPath, fmWrite)
      drvStepsOpen = true
      drvStepsFile.writeLine(DrvStepsHeader)
      flushFile(drvStepsFile)
    drvLog("local", "driver_load", fmt"initial={drvInitialW}x{drvInitialH} sequence={drvSequenceName} steps={drvSteps.len} hold_ms={drvHoldMs}")

  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D) {.order: 50.} =
    if app.headless or drvState == Done: return
    let now = drvNowNs()
    case drvState
    of Warmup:
      if drvFramesDrawn >= 3:
        drvDrawTimes.setLen(0)
        drvPresentedPixels = 0
        drvConfigTransitions = 0
        drvLastDrawW = -1
        drvLastDrawH = -1
        drvFirstSeq = drvFramesDrawn
        drvMeasureStartNs = now
        let t = now().utc
        drvTimestamp = t.format("yyyy-MM-dd") & "T" & t.format("HH:mm:ss") & "Z"
        drvLog("local", "measure_start", fmt"sequence={drvSequenceName} steps={drvSteps.len} hold_ms={drvHoldMs}")
        drvStepIdx = 0
        drvDoResize(app, drvSteps[0].w, drvSteps[0].h)
    of AwaitConfigure:
      let d = artist.drawableSize()
      if int(d.x) == drvTargetW and int(d.y) == drvTargetH:
        drvConfigureMs = float64(now - drvTSendNs) / 1e6
        drvLog("local", "drawable_at_target", fmt"{drvTargetW}x{drvTargetH} after_ms={drvConfigureMs:.3f}")
        drvState = AwaitFirstFrame
      elif not drvFallbackTried and now - drvTSendNs > 1_000_000_000'i64:
        drvFallbackTried = true
        if getEnv("SWAYSOCK").len > 0:
          let cmd = "swaymsg output HEADLESS-1 res " & $drvTargetW & "x" & $drvTargetH
          let (outp, rc) = execCmdEx(cmd)
          discard outp
          drvLog("out", "SWAYMSG_OUTPUT_RES", fmt"{drvTargetW}x{drvTargetH} rc={rc}")
          discard setWindowSize(app.window, cint(drvTargetW), cint(drvTargetH))
        else:
          drvLog("local", "fallback_skipped_no_swaysock", "")
      if drvState == AwaitConfigure and now - drvTSendNs > 15_000_000_000'i64:
        drvFail(app, fmt"step {drvStepIdx} to {drvTargetW}x{drvTargetH}: drawable never reached target")
        return
      ui.gui.wakeIn(initDuration(milliseconds = 1))
    of AwaitFirstFrame:
      if drvLastDrawNs >= drvTSendNs and drvLastDrawW == drvTargetW and drvLastDrawH == drvTargetH:
        drvFirstFrameMs = float64(drvLastDrawNs - drvTSendNs) / 1e6
        drvLog("local", "first_present_at_target", fmt"{drvTargetW}x{drvTargetH} after_ms={drvFirstFrameMs:.3f}")
        drvHoldFrames0 = drvFramesDrawn
        drvHoldPixels0 = drvPresentedPixels
        drvHoldUntilNs = now + int64(drvHoldMs) * 1_000_000'i64
        drvState = Hold
      elif now - drvTSendNs > 15_000_000_000'i64:
        drvFail(app, fmt"step {drvStepIdx} to {drvTargetW}x{drvTargetH}: no frame presented at target size")
        return
      ui.gui.wakeIn(initDuration(milliseconds = 1))
    of Hold:
      if now >= drvHoldUntilNs:
        var st: StepStat
        st.fromW = if drvStepIdx == 0: drvInitialW else: drvSteps[drvStepIdx - 1].w
        st.fromH = if drvStepIdx == 0: drvInitialH else: drvSteps[drvStepIdx - 1].h
        st.toW = drvTargetW
        st.toH = drvTargetH
        st.configureMs = drvConfigureMs
        st.firstFrameMs = drvFirstFrameMs
        st.framesInHold = drvFramesDrawn - drvHoldFrames0
        st.pixelsInHold = drvPresentedPixels - drvHoldPixels0
        drvStepStats.add st
        drvConfigureLatencies.add st.configureMs
        drvFirstFrameLatencies.add st.firstFrameMs
        if drvStepsOpen:
          drvStepsFile.writeLine(fmt"{drvTimestamp},{drvStepIdx},{st.fromW},{st.fromH},{st.toW},{st.toH},{st.configureMs:.3f},{st.firstFrameMs:.3f},{drvHoldMs},{st.framesInHold},{st.pixelsInHold * 4},{st.pixelsInHold},0.000,0")
          flushFile(drvStepsFile)
        stdout.writeLine(fmt"benchResize: step {drvStepIdx}: {st.fromW}x{st.fromH} -> {st.toW}x{st.toH} configure {st.configureMs:.1f}ms first-present {st.firstFrameMs:.1f}ms hold presents {st.framesInHold}")
        flushFile(stdout)
        inc drvStepIdx
        if drvStepIdx < drvSteps.len:
          drvDoResize(app, drvSteps[drvStepIdx].w, drvSteps[drvStepIdx].h)
          ui.gui.wakeIn(initDuration(milliseconds = 1))
        else:
          drvFinish(app)
      else:
        ui.gui.wakeIn(initDuration(nanoseconds = max(1'i64, drvHoldUntilNs - now)))
    of Done:
      discard

  proc draw*(ui: var WidgetUi, artist: Artist2D) {.order: 150.} =
    if artist == nil: return
    let d = artist.drawableSize()
    let w = int(d.x)
    let h = int(d.y)
    drvLastDrawNs = drvNowNs()
    if w != drvLastDrawW or h != drvLastDrawH:
      inc drvConfigTransitions
      drvLastDrawW = w
      drvLastDrawH = h
    inc drvFramesDrawn
    drvPresentedPixels += int64(max(0, w)) * int64(max(0, h))
    drvDrawTimes.add drvLastDrawNs


when isMainModule:
  var startW = 3840
  var startH = 2160
  var ai = 1
  while ai <= paramCount():
    if paramStr(ai) == "--width" and ai + 1 <= paramCount():
      startW = parseInt(paramStr(ai + 1)); inc ai
    elif paramStr(ai) == "--height" and ai + 1 <= paramCount():
      startH = parseInt(paramStr(ai + 1)); inc ai
    inc ai
  startApplication(ApplicationConfig(
    applicationId: "ellipse-bench-resize", title: "Ellipse Bench Resize",
    size: vec2(float32(startW), float32(startH))))
  quit(drvExitCode)
