import std/[hashes, monotimes, options, os, strutils, times]
import bumpy
import chroma
import ../applications
import ../ui/widgets
import ./client
import ./hotload
import ./protocol
import ./remoteView

type ClientMode = enum
  ClientMode.Plain, ClientMode.Hotload

var clientMode = ClientMode.Plain
var dumbSession: RemoteSession
var dumbSocketPath = ""
var dumbProjectDir = ""
var dumbMainFile = "playground.nim"
var dumbSizeSpec = ""
var supervisor: HotloadSupervisor
var errorScroll: ScrollPosition
var copiedAtTicks: int64
var lastReconnectTicks: int64
var sessionGeneration: int
var lastFrameCounter: uint32
var buildLogVisibleUntilTicks: int64
var lastBuildOutputLen: int

proc parseClientArgs() =
  var i = 1
  while i <= paramCount():
    let arg = paramStr(i)
    case arg
    of "--hotload":
      clientMode = ClientMode.Hotload
      dumbProjectDir = "."
      if i + 1 <= paramCount() and not paramStr(i + 1).startsWith('-'):
        dumbProjectDir = paramStr(i + 1)
        inc i
    of "--main":
      if i + 1 <= paramCount():
        dumbMainFile = paramStr(i + 1)
        inc i
    of "--socket":
      if i + 1 <= paramCount():
        dumbSocketPath = paramStr(i + 1)
        inc i
    of "--size":
      if i + 1 <= paramCount():
        dumbSizeSpec = paramStr(i + 1)
        inc i
    else:
      if not arg.startsWith('-'):
        dumbSocketPath = arg
    inc i
  if clientMode == ClientMode.Hotload:
    if dumbProjectDir == ".":
      dumbProjectDir = getCurrentDir()
    if dumbSocketPath.len == 0:
      dumbSocketPath = dumbProjectDir / "bin" / ".hotload.sock"
  else:
    if dumbSocketPath.len == 0:
      dumbSocketPath = getEnv("ELLIPSE_STREAM")
    if dumbSocketPath.len == 0:
      dumbSocketPath = "/tmp/ellipse-stream.sock"

proc errorOutputCommand(ui: var WidgetUi; output: string;
                        lines: seq[string]): DrawCommand =
  let font = ui.font
  let ink = ui.theme.text
  let lineH = if font != nil: font.lineHeight(14) else: 18'f32
  CustomDraw(
    signature: hash((output.len, hash(output), ink.r, ink.g, ink.b)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      if font == nil: return
      for idx, line in lines:
        let y = bounds.y + 14 + float32(idx) * lineH
        if y > bounds.y + bounds.h: break
        font.drawWidgetText(artist, line,
          rect(bounds.x + 14, y, max(0'f32, bounds.w - 28), lineH), 14, ink))

proc buildOutputScreen(ui: var WidgetUi; title, subtitle, output: string;
                       showCopy, autoScroll: bool): WidgetNode =
  let lines = output.splitLines()
  let font = ui.font
  let lineH = if font != nil: font.lineHeight(14) else: 18'f32
  let view = ui.viewport()
  let bodyH = float32(lines.len) * lineH + 28
  if autoScroll:
    errorScroll.offset = bodyH
  let copied = copiedAtTicks > 0 and
    getMonoTime().ticks - copiedAtTicks < 2_000_000_000
  let command = errorOutputCommand(ui, output, lines)
  let contentId = widgetId("hotload/output-body")
  let scroller = scrollArea("hotload/output", errorScroll,
    max(200'f32, view.w - 64), max(160'f32, view.h - 300)):
    box(contentId, width = px(max(200'f32, view.w - 64)),
        height = px(bodyH), id = contentId)
  ui.gui.paint(contentId, fill(ui.theme.panel))
  ui.gui.paint(contentId, command)
  let footer: WidgetNode =
    if showCopy:
      ui.build:
        row([
          Button(widgetId("hotload/copy"), if copied: "Copied \u2713" else: "Copy output"),
          Label( "last build " & supervisor.lastBuildAt, size = 13, muted = true, height = 20)
        ], gap = 12'px)
    else:
      ui.build:
        Label( "Streaming compiler output live \u2014 the app appears when the build succeeds.",
          size = 13, muted = true, height = 20)
  result = ui.build:
    column([
      Label( title, size = 26, height = 36),
      Label( subtitle, size = 14, muted = true, height = 22),
      scroller,
      footer
    ], gap = 14'px, padding = 28'px, align = AlignStart)
  if showCopy and ui.activated(widgetId("hotload/copy")):
    discard setClipboardText(output)
    copiedAtTicks = getMonoTime().ticks
    ui.invalidateAll()

proc errorScreen(ui: var WidgetUi): WidgetNode =
  buildOutputScreen(ui, "Build failed",
    "The headless app was stopped. Fix the code and save \u2014 the rebuild runs automatically.",
    supervisor.output, true, false)

proc notificationsActive(): bool =
  supervisor != nil and not supervisor.failed() and
    (supervisor.building or getMonoTime().ticks < buildLogVisibleUntilTicks)

proc notificationsCommand(ui: var WidgetUi): DrawCommand =
  let font = ui.font
  let ink = ui.theme.text
  let shadow = color(0.0, 0.0, 0.0, 0.55)
  let allLines = supervisor.liveOutput.splitLines()
  var tail: seq[string] = @[]
  let firstLine = max(0, allLines.len - 8)
  for i in firstLine ..< allLines.len:
    tail.add allLines[i]
  var tailText = ""
  for line in tail:
    tailText &= line & "\n"
  let lineH = if font != nil: font.lineHeight(12) else: 16'f32
  CustomDraw(
    signature: hash((tailText, supervisor.building)),
    paint: proc(artist: Artist2D; bounds: bumpy.Rect; options: DrawOptions) =
      if font == nil: return
      for idx, line in tail:
        let y = bounds.y + bounds.h - 16 - float32(tail.len - idx) * lineH
        let w = max(0'f32, bounds.w - 32)
        font.drawWidgetText(artist, line,
          rect(bounds.x + 16, y + 1, w, lineH), 12, shadow)
        font.drawWidgetText(artist, line,
          rect(bounds.x + 15, y, w, lineH), 12, ink))

proc initialScreen(ui: var WidgetUi): WidgetNode =
  let command = notificationsCommand(ui)
  result = ui.build:
    box(widgetId("hotload/initial"), width = containerFraction(1.0'f32),
        height = containerFraction(1.0'f32), id = widgetId("hotload/initial")):
      fill(ui.theme.background)
      ui.textPaint("Connecting\u2026", 15, ui.theme.muted)
      command

proc hotloadBody(ui: var WidgetUi; artist: Artist2D): WidgetNode =
  if supervisor != nil and supervisor.failed():
    result = errorScreen(ui)
  elif dumbSession == nil:
    result = initialScreen(ui)
  else:
    result = DumbClient(ui, "remote", dumbSocketPath, artist = artist)
    if notificationsActive():
      ui.gui.paint(widgetId("remote"), notificationsCommand(ui))

plugin DumbClient:
  proc load*(app: Application, ui: var WidgetUi, artist: Artist2D) {.order: -101.} =
    if dumbSession != nil or supervisor != nil: return
    parseClientArgs()
    if clientMode == ClientMode.Hotload:
      supervisor = newHotloadSupervisor(dumbProjectDir, dumbMainFile,
        dumbSocketPath, dumbSizeSpec)
      dumbSocketPath = supervisor.socketPath
      supervisor.start()
    else:
      dumbSession = newRemoteSession(dumbSocketPath, waitForHello = true)
      registerRemoteSession(widgetId("remote"), dumbSession)
      dumbSession.poll(artist)


  proc update*(app: var Application, ui: var WidgetUi, uiInput: var WidgetInput,
               artist: Artist2D) {.order: -101.} =
    if clientMode == ClientMode.Hotload:
      if supervisor == nil: return
      let now = getMonoTime().ticks
      let previousState = supervisor.state
      if dumbSession != nil and dumbSession.terminal: supervisor.onBeforeRestart = nil
      supervisor.pollTick(now)
      if supervisor.state != previousState or lastBuildOutputLen != supervisor.liveOutput.len:
        lastBuildOutputLen = supervisor.liveOutput.len
        ui.gui.requestFrame()
      if supervisor.building:
        buildLogVisibleUntilTicks = now + 2_500_000_000
      if dumbSession != nil:
        dumbSession.poll(artist)
        if dumbSession.frameSeq() != lastFrameCounter:
          lastFrameCounter = dumbSession.frameSeq()
          ui.gui.requestFrame()
      let running = supervisor.serverRunning()
      let replacedPeer = sessionGeneration != supervisor.serverGeneration
      let waitingForConnection = running and (dumbSession == nil or
        (dumbSession.closed and dumbSession.canReconnect(replacedPeer)))
      if waitingForConnection and now - lastReconnectTicks >= 25_000_000:
        lastReconnectTicks = now
        var connected: bool
        if dumbSession == nil:
          try:
            dumbSession = newRemoteSession(dumbSocketPath, waitForHello = true)
            connected = true
          except CatchableError:
            discard
        else:
          connected = dumbSession.tryReconnect(replacedPeer)
        if connected:
          sessionGeneration = supervisor.serverGeneration
          registerRemoteSession(widgetId("remote"), dumbSession)
          ui.gui.invalidate(widgetId("remote"))
          ui.gui.requestFrame()
      if dumbSession != nil and not dumbSession.closed:
        supervisor.onBeforeRestart = proc() =
          dumbSession.sendEditorCmd(ReloadStop())
      else:
        supervisor.onBeforeRestart = nil
      let waitingForFrame = running and dumbSession != nil and
        not dumbSession.closed and not dumbSession.hasFrame
      if supervisor.needsPoll() or waitingForConnection or waitingForFrame:
        let delay = if waitingForConnection: 25 else: 100
        ui.gui.wakeAt(getMonoTime() + initDuration(milliseconds = delay))
    else:
      if dumbSession == nil: return
      dumbSession.poll(artist)
      if dumbSession.terminal:
        app.stop()
      elif dumbSession.closed:
        let now = getMonoTime().ticks
        if now - lastReconnectTicks >= 25_000_000:
          lastReconnectTicks = now
          if dumbSession.tryReconnect():
            registerRemoteSession(widgetId("remote"), dumbSession)
            ui.gui.invalidate(widgetId("remote"))
            ui.gui.requestFrame()
        if dumbSession.closed:
          ui.gui.wakeAt(getMonoTime() + initDuration(milliseconds = 25))
      if dumbSession.frameSeq() != lastFrameCounter:
        lastFrameCounter = dumbSession.frameSeq()
        ui.gui.requestFrame()

  proc buildUi*(ui: var WidgetUi, root: var WidgetNode, artist: Artist2D) =
    if clientMode == ClientMode.Hotload:
      if supervisor == nil: return
      root = ui.build:
        hotloadBody(ui, artist)
    else:
      if dumbSession == nil: return
      root = ui.build:
        DumbClient(ui, "remote", dumbSocketPath, artist = artist)

  proc unload*() =
    if supervisor != nil: supervisor.stop()
    if dumbSession != nil:
      dumbSession.close()
      dumbSession = nil

when isMainModule:
  startApplication(ApplicationConfig(
    applicationId: "ellipse-stream-client", title: "Ellipse Stream Client",
    size: vec2(1280, 720)))
