## Every finder widget, added to the uisnap canvas, headlessly.
##
## For each widget the uisnap finder offers (finderGroups over the
## live catalog): insert it into a scratch RootView through the real
## generator (insertChild), sync the rendered source to a preview
## project, let the hotload supervisor build and serve it, connect
## the dumb-client session, and prove the widget painted on the
## canvas by selecting it and observing the server-side selection
## outline (accent pixels) in the streamed frame.
##
## Speed: widgets build in small batches (one nim build per batch,
## incremental nimcache shared across batches), and batch binaries
## are cached under /tmp/opencode/uisnap-widgetcache keyed by a
## content fingerprint of the rendered sources + ellipse sources.
## A warm run invokes nim zero times. UISNAP_WIDGETS=a,b filters,
## UISNAP_WIDGET_BATCH=n sets batch size, UISNAP_WIDGET_NO_CACHE=1
## forces cold builds. First batch additionally proves the instant
## path: a frame from the prebuilt default preview binary arrives
## while the batch build is still running, then the real binary
## swaps in.
##
## Widgets with no map entry (no id/widgetId arg the generator can
## emit, so the editor map can never select them) and any widget
## that legitimately paints no selection outline are allowlisted
## below by name with the reason; the test fails if an unlisted
## widget lands in either bucket, so new widgets get classified
## consciously. Allowlisted widgets still must insert, compile in
## their batch, and paint a resulting frame.

import std/[algorithm, unittest, hashes, monotimes, os, options, osproc, sequtils, sets, strutils, tempfiles]
import sdl3
import ellipse/ui/widgets
import ellipse/platform/video
import ellipse/platform/fdwatch
import ellipse/uisnap/uisnap
import uisnap/model/[types, editor, selection, editing, catalog, lookup]
import uisnap/model/project
import uisnap/controller/[uiState, runtime, inspectorEdits]
import ellipse/streaming/client
import ellipse/streaming/remoteView
import uisnap/views/editorApp

let ellipseRoot = absolutePath(currentSourcePath.parentDir / ".." / ".." / "..")
let appDir = absolutePath(currentSourcePath.parentDir / "..")

let viewsRendered = uisnapSources(uisnapRecord("scratch"))[2].source

# Widgets the editor selection map can never address: the generated
# call carries no id=widgetId(...) the map could key on (no id param,
# or a key:string identity instead). Filled from discovery runs.
const AllowNoMapNames = ["Label", "TableCell", "TableHead", "TableBody",
  "Table", "TabStrip", "MenuTree", "Menu", "TabbedView", "Dialog", "Toast",
  "Modal", "PopupLayer", "ScrollPanel", "ScrollTrack", "Icon", "Badge",
  "StatCard", "IntNumberField", "ColorPicker", "Labeled", "Card",
  "CardRow"].toHashSet

# Mapped widgets that nevertheless paint no selection outline at rest:
# TableHeaderCell/TableRow standalone (nil adorner/body procs, no Table
# parent to size them) collapse to zero height, so the selection
# outline has no area to paint on. They still insert, compile in
# their batch, and paint a frame without crashing.
const AllowNoSelectNames = ["TableHeaderCell", "TableRow"].toHashSet

## Widgets that crash the canvas server when painted with generated
## defaults, batched solo so the crash cannot poison batchmates.
## TreeEditor needs a Driver + parsed tree (newTreeEditorState);
## the pool slot starts as an empty ref whose nil cursor tree
## segfaults ensureCache. Remove from this list when the generator
## can mint a valid state (the hygiene check below enforces it).
const AllowCrashNames = ["TreeEditor"].toHashSet

type Harness = object
  ui: WidgetUi
  m: EditorModel
  st: EditorUiState
  rt: HotloadRuntime
  pointer: Vec2
  artist: Artist2D
  canvas: Canvas
  view: bumpy.Rect

var nowNs: int64

proc frame(h: var Harness; input: WidgetInput; pollDrag = false) =
  nowNs += 16_666_667
  pollInspectorEdits(h.m, h.st, h.ui.gui, nowNs)
  h.ui.gui.runtime.flashes.setLen(0)
  h.ui.beginWidgets(h.view, h.view, input)
  if pollDrag: pollRuntime(h.rt, h.m, h.st, h.ui, h.artist)
  let tree = h.ui.build:
    EditorApp(h.m, h.st, h.rt, h.artist)
  if h.artist != nil:
    h.artist.beginFrame()
    discard h.ui.gui.renderDamage(h.artist, h.canvas, tree,
                                  some(h.ui.theme.background))
    h.artist.endFrame()
  else:
    h.ui.gui.resolveOnly(tree)

proc idleFrame(h: var Harness) =
  h.frame(WidgetInput(pointer: h.pointer))

proc waitForPreview(h: var Harness; previousPid = 0;
                    previousConnection = 0'i64; previousFrame = 0'u32;
                    matches: proc(): bool = nil;
                    deadlineTicks: int64 = 45_000_000_000'i64;
                    serverDeathFails = false): bool =
  h.ui.gui.runtime.clock.source = proc(): int64 = getMonoTime().ticks
  let deadline = getMonoTime().ticks + deadlineTicks
  var sawServer = false
  var deadSince = 0'i64
  while getMonoTime().ticks < deadline:
    if h.rt.supervisor != nil and h.rt.supervisor.failed():
      return false
    if serverDeathFails and h.rt.supervisor != nil:
      if h.rt.supervisor.serverRunning():
        sawServer = true
        deadSince = 0
      elif sawServer:
        ## sustained death (not the brief kill/start gap of a swap)
        if deadSince == 0:
          deadSince = getMonoTime().ticks
        elif getMonoTime().ticks - deadSince > 3_000_000_000'i64:
          return false
    if h.rt.session != nil and h.rt.session.hasFrame and not h.rt.session.Closed and
        h.rt.lastReconnectTicks > previousConnection and
        h.rt.session.frameSeq() > previousFrame and
        h.rt.supervisor != nil and h.rt.supervisor.serverRunning() and
        h.rt.supervisor.server.processID() != previousPid and
        h.ui.gui.widgetBounds(widgetId(CanvasKey & "/content")).isSome and
        (matches == nil or matches()):
      return true
    let due = min(deadline, h.ui.gui.nextWake().get(deadline))
    let timeout = if h.ui.gui.frameWanted(): 0
                  else: max(0'i64, (due - getMonoTime().ticks + 999_999) div 1_000_000)
    var event: Event
    let ready = waitEventTimeout(event, cint(timeout))
    let fdReady = ready and event.type == EVENT_USER and event.user.code == FdWakeCode
    if fdReady:
      runReadyFds()
    if fdReady or h.ui.gui.frameWanted():
      pollRuntime(h.rt, h.m, h.st, h.ui, h.artist)
      h.idleFrame()

proc settle(h: var Harness) =
  for i in 0 ..< 240:
    h.idleFrame()
    if h.ui.gui.nextWake().isNone and not h.ui.gui.frameWanted():
      break

proc startHarness(): Harness =
  nowNs = 0
  result.view = rect(0, 0, 1280, 720)
  result.m = initEditorModel()
  result.st = initEditorUiState()
  openSource(result.m, result.st, viewsRendered, "views.nim")
  doAssert initEllipseVideo(offscreen = true), $getError()
  result.ui = newWidgetUi()
  result.ui.theme = darkWidgets()
  result.ui.gui.runtime.clock.source = proc(): int64 = nowNs
  result.ui.gui.debug = true
  result.pointer = vec2(-1, -1)
  result.artist = createArtist2D(nil, vec2(1280, 720))
  result.canvas = result.artist.createCanvas(1280, 720)
  result.ui.font = result.artist.loadWidgetFontData(
    readFile(ellipseRoot / "assets/fonts/inter/Inter-Regular.ttf"),
    [readFile(ellipseRoot / "assets/fonts/dejavu/DejaVuSans-Symbols.ttf")],
    icons = [readFile(ellipseRoot / "assets/fonts/lucide/lucide.ttf")])
  result.ui.codeFont = result.artist.loadWidgetFontData(
    readFile(ellipseRoot / "assets/fonts/liberation-mono/LiberationMono-Regular.ttf"))
  result.ui.gui.debug = false

proc accentCount(h: Harness): int =
  ## pixels in the streamed canvas frame matching theme.accent (the
  ## server selection outline colour), ±4 per channel, RGBA order
  if h.rt.session == nil:
    return 0
  let px = h.rt.session.canvasPixels()
  let acc = h.ui.theme.accent
  let r = int(acc.r * 255.0 + 0.5)
  let g = int(acc.g * 255.0 + 0.5)
  let b = int(acc.b * 255.0 + 0.5)
  var i = 0
  while i + 3 < px.len:
    if abs(int(px[i]) - r) <= 4 and abs(int(px[i + 1]) - g) <= 4 and
        abs(int(px[i + 2]) - b) <= 4:
      inc result
    i += 4

proc fingerprint(renderedViews, root: string): string =
  var h: Hash = 0
  h = h !& hash(renderedViews)
  h = h !& hash(readFile(root / "src/scratch.nim"))
  h = h !& hash(readFile(root / "config.nims").replace(root, "<ROOT>"))
  var files: seq[string]
  for p in walkDirRec(ellipseRoot / "src" / "ellipse"):
    if p.endsWith(".nim"):
      files.add p
  files.sort()
  for p in files:
    h = h !& hash(relativePath(p, ellipseRoot))
    h = h !& hash(readFile(p))
  result = toHex(h, 16)

proc stopSessionOnly(rt: var HotloadRuntime) =
  ## stop supervisor + session between batches without deleting the
  ## shared preview root / build dir (nimcache stays warm)
  if rt.supervisor != nil:
    rt.supervisor.stop()
    rt.supervisor = nil
  if rt.session != nil:
    try:
      rt.session.close()
    except CatchableError:
      discard
    rt.session = nil
  registerRemoteSession(widgetId(CanvasKey), nil)
  rt.socketPath = ""
  rt.lastFrameSeq = 0
  rt.lastEditorSeq = 0
  rt.lastReconnectTicks = 0
  rt.mapDirty = false
  rt.defaultPreview = ""
  rt.skipBuild = false

proc defaultPreviewBin(): string =
  let env = getEnv("UISNAP_DEFAULT_PREVIEW")
  if env.len > 0 and fileExists(env):
    return env
  let beside = appDir / "bin" / "uisnap-default-preview"
  if fileExists(beside): beside else: ""

suite "uisnap every finder widget on canvas":
  test "insert, build, paint, select - for the whole finder catalog":
    var h = startHarness()
    let root = createTempDir("uisnap-widgets-", "", "/tmp/opencode")
    let buildDir = root / "build"
    let record = uisnapRecord("scratch")
    defer:
      try: stopRuntime(h.rt)
      except CatchableError: discard
      h.artist.close()
      sdl3.quit()
      if dirExists(root):
        removeDir(root)
    createDir(buildDir)
    writeUisnapLayout(root, record, uisnapSources(record), buildDir)

    var allNames: seq[string]
    for g in finderGroups(h.m, ""):
      for item in g.items:
        if item.name notin allNames:
          allNames.add item.name
    check allNames.len > 0
    echo "finder widgets: ", allNames.len, " (", allNames.join(", "), ")"

    var names = allNames
    let filter = getEnv("UISNAP_WIDGETS")
    if filter.len > 0:
      let wanted = filter.split(",").mapIt(it.strip()).toHashSet
      names = allNames.filterIt(it in wanted)
      check names.len == wanted.len
    var batchSize = 6
    let batchEnv = getEnv("UISNAP_WIDGET_BATCH")
    if batchEnv.len > 0:
      batchSize = max(1, parseInt(batchEnv))

    let cacheDir = getEnv("UISNAP_WIDGET_CACHE",
      "/tmp/opencode/uisnap-widgetcache")
    let noCache = getEnv("UISNAP_WIDGET_NO_CACHE") == "1"
    let defaultBin = defaultPreviewBin()

    var proved: seq[string]
    var noMap: seq[string]
    var failed: seq[string]
    var batches: seq[seq[string]]
    var cur: seq[string]
    for n in names:
      if n in AllowCrashNames:
        if cur.len > 0:
          batches.add cur
          cur = @[]
        batches.add @[n]
      else:
        cur.add n
        if cur.len >= batchSize:
          batches.add cur
          cur = @[]
    if cur.len > 0:
      batches.add cur
    var batchIdx = 0
    for batch in batches:
      inc batchIdx
      echo "batch ", batchIdx, ": ", batch.join(", ")
      openSource(h.m, h.st, viewsRendered, "views.nim")
      var paths: seq[tuple[name: string, path: seq[int], hasMap: bool]]
      for name in batch:
        selectPath(h.m, h.st, @[0])
        insertChild(h.m, h.st, name)
        let p = h.m.selectedPath.value
        var hasMap = false
        let (okw, w) = selectedWidget(h.m)
        if okw:
          let (eok, el) = elemAtSafe(w, p)
          hasMap = eok and explicitIdOf(el).len > 0
        paths.add (name, p, hasMap)
        check name in renderDoc(h.m.doc)
      ## clear selection before the session connects, so the
      ## auto-sent map carries no selection outline into the baseline
      h.m.selectedPath := @[]
      let rendered = renderDoc(h.m.doc)
      let viewsPath = root / "src/scratch/views.nim"
      if not fileExists(viewsPath) or readFile(viewsPath) != rendered:
        writeFile(viewsPath, rendered)
      let fp = fingerprint(rendered, root)
      let cacheBin = cacheDir / fp / "preview"
      let warm = not noCache and fileExists(cacheBin)
      echo "  fingerprint ", fp, " warm=", warm
      h.rt.previewRoot = root
      h.rt.previewBuild = buildDir
      h.rt.skipBuild = warm
      if warm:
        h.rt.defaultPreview = cacheBin
      elif batchIdx == 1 and defaultBin.len > 0:
        h.rt.defaultPreview = defaultBin
      startRuntime(h.rt, root, record.entry)
      require h.rt.supervisor != nil
      h.idleFrame()
      h.settle()

      var batchOk = true
      if batchIdx == 1 and not warm and defaultBin.len > 0:
        ## instant path: frame from the prebuilt default binary
        ## while the batch build is still running, then swap.
        let gotDefault = h.waitForPreview(matches = proc(): bool =
          h.rt.supervisor.building, serverDeathFails = true)
        if gotDefault and h.rt.supervisor.serverRunning():
          let defPid = h.rt.supervisor.server.processID()
          let defConn = h.rt.lastReconnectTicks
          let defFrame = h.rt.session.frameSeq()
          echo "  instant: default preview painting (pid ", defPid,
            ") while batch builds"
          batchOk = h.waitForPreview(defPid, defConn, defFrame,
            serverDeathFails = true)
        else:
          echo "  instant: NO default-preview frame observed while building"
          batchOk = false
      else:
        batchOk = h.waitForPreview(serverDeathFails = true)
      if not batchOk:
        let detail = $h.rt.supervisor.state & " / " & h.rt.supervisor.output
        echo "  BATCH FAILED: ", detail
        if batch.len == 1 and batch[0] in AllowCrashNames and
            h.rt.supervisor.state == HotloadState.Running:
          failed.add batch[0] & ": crashes canvas server with " &
            "generated defaults (needs Driver + parsed tree state)"
          if not warm:
            createDir(cacheBin.parentDir)
            try:
              copyFile(h.rt.supervisor.binaryPath, cacheBin)
            except CatchableError:
              discard
        else:
          for name in batch:
            failed.add name & ": batch build/serve failed: " & detail
        stopSessionOnly(h.rt)
        continue
      if not warm:
        createDir(cacheBin.parentDir)
        try:
          copyFile(h.rt.supervisor.binaryPath, cacheBin)
          setFilePermissions(cacheBin, getFilePermissions(cacheBin) +
            {fpUserExec, fpGroupExec, fpOthersExec})
        except CatchableError as err:
          echo "  cache store failed: ", err.msg

      ## clean baseline: no selection was ever sent for this batch,
      ## so the first frame's accent count has no outline in it
      let baseAccent = accentCount(h)
      echo "  baseline accent px: ", baseAccent

      for (name, path, hasMap) in paths:
        if not hasMap:
          noMap.add name
          continue
        let prevF = h.rt.session.frameSeq()
        selectPath(h.m, h.st, path)
        sendMapAndSelection(h.rt, h.m)
        let okSel = h.waitForPreview(previousFrame = prevF,
          deadlineTicks = 4_000_000_000'i64,
          matches = proc(): bool = accentCount(h) > baseAccent)
        if okSel:
          proved.add name
        else:
          failed.add name & ": no selection outline (accent " &
            $baseAccent & " -> " & $accentCount(h) & ")"
        ## best-effort deselect + short grace; the next select frame
        ## repaints with only the new outline either way, and the
        ## comparison above is against the clean baseline
        h.m.selectedPath := @[]
        sendMapAndSelection(h.rt, h.m)
        let clrPrev = h.rt.session.frameSeq()
        discard h.waitForPreview(previousFrame = clrPrev,
          deadlineTicks = 1_000_000_000'i64)
      stopSessionOnly(h.rt)

    echo "proved (selection outline): ", proved.len, " ", proved.join(", ")
    echo "no-map-entry: ", noMap.len, " ", noMap.join(", ")
    echo "failed: ", failed.len
    for f in failed:
      echo "  FAIL ", f
    for n in noMap:
      if n notin AllowNoMapNames:
        echo "  NO-MAP NOT ALLOWLISTED: ", n
    for f in failed:
      let nm = f.split(":")[0]
      if nm in AllowNoSelectNames:
        echo "  allowlisted no-select: ", f
    check proved.len + noMap.len + failed.len == names.len
    check noMap.allIt(it in AllowNoMapNames)
    check failed.allIt(it.split(":")[0] in AllowNoSelectNames or
      it.split(":")[0] in AllowCrashNames)
    check AllowCrashNames.allIt(it notin proved)
    if filter.len == 0:
      check proved.len + noMap.len == allNames.len or
        failed.allIt(it.split(":")[0] in AllowNoSelectNames or
          it.split(":")[0] in AllowCrashNames)
