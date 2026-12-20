import std/[algorithm, math, monotimes, options, os, strformat, strutils, times]
import ellipse/streaming/[codec, protocol, transport]

const csvHeader = "timestamp_utc,git_sha,git_dirty,host,bench,width,height,scale,duration_s,tick_ms,frames,fps,interval_mean_ms,interval_p50_ms,interval_p95_ms,interval_p99_ms,interval_max_ms,decode_mean_ms,decode_p95_ms,decode_max_ms,wire_bytes,wire_megabytes_per_sec,pixels_received,rects_received,raw_frames,rle_frames,seq_first,seq_last,seq_gaps,config_count,canvas_w,canvas_h,events_hello,events_configure,events_cursor,events_bye,events_editor_state,sent_hello,sent_viewport,sent_focus,sent_ack,sent_quit,perf,resizes,resize_configure_mean_ms,resize_configure_p95_ms,resize_first_frame_mean_ms,resize_first_frame_p95_ms,resize_first_frame_max_ms"

type Capture = object
  fd: cint
  decoder: FrameDecoder
  measuring: bool
  gotConfigure: bool
  gotFrame: bool
  closed: bool
  canvasW: int
  canvasH: int
  configCount: int
  wireBytes: int64
  pixelsReceived: int64
  rectsReceived: int64
  rawFrames: int
  rleFrames: int
  seqFirst: int64
  seqLast: int64
  seqGaps: int64
  hasSeq: bool
  lastReceiptNs: int64
  intervalsNs: seq[int64]
  decodeNs: seq[int64]
  recvCounts: array[13, int] ## per MessageKind, measured window only
  sentCounts: array[13, int] ## per MessageKind, whole session
  startNs: int64 ## connect time; event-log timestamps are ms since this
  events: File
  eventsOpen: bool

proc nowNs(): int64 {.inline.} =
  getMonoTime().ticks

proc resetStats(c: var Capture) =
  c.wireBytes = 0
  c.pixelsReceived = 0
  c.rectsReceived = 0
  c.rawFrames = 0
  c.rleFrames = 0
  c.seqFirst = 0
  c.seqLast = 0
  c.seqGaps = 0
  c.hasSeq = false
  c.lastReceiptNs = 0
  c.intervalsNs.setLen(0)
  c.decodeNs.setLen(0)
  c.configCount = 0
  c.recvCounts = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  # sentCounts intentionally survive resetStats: sent_* columns are
  # whole-session totals (hello/viewport/focus handshake + acks + quit),
  # while recvCounts / configCount describe the measured window only.

proc cleanField(s: string): string =
  result = s
  for i in 0 ..< result.len:
    if result[i] in {',', ' ', '\t', '\n', '\r'}:
      result[i] = '_'

proc logEvent(c: var Capture; dir, kind, detail: string) =
  ## One stateful (non-frame) event per line in the --events log.
  ## Acks are counted in sentCounts but not logged per frame.
  if not c.eventsOpen: return
  let ms = float64(nowNs() - c.startNs) / 1e6
  c.events.writeLine(fmt"{ms:.3f},{dir},{kind},{cleanField(detail)}")
  flushFile(c.events)

proc sendMsg(c: var Capture; kind: MessageKind; seq: uint32;
             payload: openArray[byte]; detail = ""): bool =
  result = sendAllBlocking(c.fd, encodeMessage(kind, seq, payload))
  if result:
    inc c.sentCounts[ord(kind)]
    if kind != mkAck:
      c.logEvent("out", $kind, detail)

proc handleMsg(c: var Capture; msg: WireMessage) =
  if c.measuring:
    inc c.recvCounts[ord(msg.kind)]
    c.wireBytes += int64(headerSize + msg.payload.len)
  case msg.kind
  of mkConfigure:
    let cfg = decodeConfigure(msg.payload)
    c.canvasW = int(cfg.canvasW)
    c.canvasH = int(cfg.canvasH)
    c.gotConfigure = true
    inc c.configCount
    c.logEvent("in", "mkConfigure", fmt"logical={int(cfg.logicalW)}x{int(cfg.logicalH)}@{cfg.pixelScale:.2f} canvas={cfg.canvasW}x{cfg.canvasH} full={cfg.full}")
  of mkFrame:
    let receiptNs = nowNs()
    let frame = decodeFramePayload(msg.seq, msg.payload)
    var expectedBytes: int64 = 0
    for r in frame.rects:
      expectedBytes += int64(r.w) * int64(r.h) * 4
    let decodeStart = nowNs()
    discard decodePixels(frame.codec, frame.pixels, int(expectedBytes))
    let decodeElapsed = nowNs() - decodeStart
    c.gotFrame = true
    if c.measuring:
      if c.lastReceiptNs > 0:
        c.intervalsNs.add receiptNs - c.lastReceiptNs
      c.lastReceiptNs = receiptNs
      c.decodeNs.add decodeElapsed
      c.pixelsReceived += expectedBytes div 4
      c.rectsReceived += int64(frame.rects.len)
      if frame.codec == codecRaw:
        inc c.rawFrames
      elif frame.codec == codecRle:
        inc c.rleFrames
      let seq = int64(frame.seq)
      if not c.hasSeq:
        c.seqFirst = seq
        c.seqLast = seq
        c.hasSeq = true
      else:
        if seq > c.seqLast + 1:
          c.seqGaps += seq - c.seqLast - 1
        c.seqLast = seq
    discard c.sendMsg(mkAck, msg.seq, [])
  of mkHello:
    let hello = decodeHello(msg.payload)
    c.logEvent("in", "mkHello", if hello.title.len > 0: hello.title else: "(no title)")
  of mkCursor:
    let cursor = decodeCursor(msg.payload)
    c.logEvent("in", "mkCursor", fmt"kind={cursor.kind} visible={cursor.visible}")
  of mkEditorState:
    let state = decodeEditorState(msg.payload)
    c.logEvent("in", "mkEditorState", fmt"hasSelection={state.hasSelection} pathLen={state.path.len} message={state.message}")
  of mkBye:
    c.logEvent("in", "mkBye", "")
    c.closed = true
  else:
    discard

proc pump(c: var Capture; untilNs: int64) =
  ## Receive and handle messages until the deadline or EOF.
  var raw: seq[byte]
  while nowNs() < untilNs and not c.closed:
    let remainingMs = int((untilNs - nowNs()) div 1_000_000)
    let timeoutMs = max(0, min(remainingMs, 50))
    let revents = pollFd(c.fd, 1.int16, timeoutMs) # POLLIN (transport.pollIn is private)
    if revents == 0:
      continue
    raw.setLen(0)
    case tryRecv(c.fd, raw)
    of rrData:
      c.decoder.feed(raw)
      while true:
        let msg = c.decoder.tryTake()
        if msg.isNone:
          break
        c.handleMsg(msg.get)
        if c.closed:
          break
    of rrEagain:
      discard
    of rrEof:
      c.closed = true

proc percentileMs(sortedNs: seq[int64]; q: float): float64 =
  if sortedNs.len == 0:
    return 0.0
  let idx = clamp(int(ceil(q * float64(sortedNs.len))) - 1, 0, sortedNs.len - 1)
  float64(sortedNs[idx]) / 1e6

proc meanMs(values: seq[int64]): float64 =
  if values.len == 0:
    return 0.0
  var total: int64 = 0
  for v in values:
    total += v
  float64(total) / float64(values.len) / 1e6

proc usage() =
  stderr.writeLine("usage: benchCapture --socket PATH [--duration SECONDS] [--width PX] [--height PX] [--scale N] [--csv PATH] [--git-sha SHA] [--git-dirty 0|1] [--host NAME] [--events PATH]")

proc main() =
  var socketPath = ""
  var durationS = 5.0
  var width = 3840
  var height = 2160
  var scale = 1'f32
  var csvPath = ""
  var gitSha = "unknown"
  var gitDirty = 0
  var hostName = ""
  var eventsPath = ""
  var perfFlag = 0
  var i = 1
  while i <= paramCount():
    let arg = paramStr(i)
    case arg
    of "--socket":
      if i + 1 > paramCount(): usage(); quit(2)
      socketPath = paramStr(i + 1); inc i
    of "--duration":
      if i + 1 > paramCount(): usage(); quit(2)
      durationS = parseFloat(paramStr(i + 1)); inc i
    of "--width":
      if i + 1 > paramCount(): usage(); quit(2)
      width = parseInt(paramStr(i + 1)); inc i
    of "--height":
      if i + 1 > paramCount(): usage(); quit(2)
      height = parseInt(paramStr(i + 1)); inc i
    of "--scale":
      if i + 1 > paramCount(): usage(); quit(2)
      scale = float32(parseFloat(paramStr(i + 1))); inc i
    of "--csv":
      if i + 1 > paramCount(): usage(); quit(2)
      csvPath = paramStr(i + 1); inc i
    of "--git-sha":
      if i + 1 > paramCount(): usage(); quit(2)
      gitSha = paramStr(i + 1); inc i
    of "--perf":
      if i + 1 > paramCount(): usage(); quit(2)
      perfFlag = parseInt(paramStr(i + 1)); inc i
    of "--events":
      if i + 1 > paramCount(): usage(); quit(2)
      eventsPath = paramStr(i + 1); inc i
    of "--host":
      if i + 1 > paramCount(): usage(); quit(2)
      hostName = paramStr(i + 1); inc i
    of "--git-dirty":
      if i + 1 > paramCount(): usage(); quit(2)
      gitDirty = parseInt(paramStr(i + 1)); inc i
    else:
      if not arg.startsWith('-') and socketPath.len == 0:
        socketPath = arg
      else:
        stderr.writeLine("benchCapture: unknown arg: ", arg)
        usage()
        quit(2)
    inc i
  if socketPath.len == 0:
    socketPath = getEnv("ELLIPSE_STREAM")
  if socketPath.len == 0:
    stderr.writeLine("benchCapture: --socket is required")
    usage()
    quit(2)

  var cap = Capture(fd: connectClient(socketPath), startNs: nowNs())
  defer: closeFd(cap.fd)
  if eventsPath.len > 0:
    let eventsParent = parentDir(eventsPath)
    if eventsParent.len > 0:
      createDir(eventsParent)
    cap.events = open(eventsPath, fmWrite)
    cap.eventsOpen = true
    cap.events.writeLine("t_ms,direction,kind,detail")
    flushFile(cap.events)
  discard cap.sendMsg(mkHello, 0, encodeHello("bench-capture"), "bench-capture")
  discard cap.sendMsg(mkViewport, 0, encodeViewport(float32(width), float32(height), scale), fmt"{width}x{height}@{scale:.2f}")
  discard cap.sendMsg(mkFocus, 0, encodeFocus(FocusMsg(windowFocused: true, viewFocused: true, pointerInside: false)), "window=true view=true pointer=false")

  # Warmup: wait for the first full frame so startup, font load and the
  # first 4K canvas paint do not skew the measured window.
  cap.measuring = false
  let warmupDeadline = nowNs() + 15_000_000_000'i64
  while not (cap.gotConfigure and cap.gotFrame) and not cap.closed and nowNs() < warmupDeadline:
    cap.pump(min(nowNs() + 250_000_000'i64, warmupDeadline))
  if cap.closed or not cap.gotFrame:
    stderr.writeLine("benchCapture: timed out waiting for first frame on ", socketPath)
    quit(1)

  cap.resetStats()
  cap.measuring = true
  cap.logEvent("local", "measure_start", fmt"duration_s={durationS:.3f} tick_ms=1")
  # One in-window stateful round trip: pointer enters the view, which
  # flips cursor visibility on the server and yields an mkCursor back.
  discard cap.sendMsg(mkFocus, 0, encodeFocus(FocusMsg(windowFocused: true, viewFocused: true, pointerInside: true)), "window=true view=true pointer=true")
  let startNs = nowNs()
  let untilNs = startNs + int64(durationS * 1e9)
  cap.pump(untilNs)
  let endNs = nowNs()
  cap.measuring = false
  cap.logEvent("local", "measure_end", fmt"frames={cap.decodeNs.len}")
  discard cap.sendMsg(mkQuit, 0, encodeText("bench done"), "bench done")
  if cap.eventsOpen:
    close(cap.events)
    cap.eventsOpen = false

  let measuredNs = max(1'i64, endNs - startNs)
  let measuredS = float64(measuredNs) / 1e9
  if cap.intervalsNs.len < 2:
    stderr.writeLine("benchCapture: only ", cap.intervalsNs.len + 1, " frames measured; refusing to append a row")
    quit(1)

  var intervals = cap.intervalsNs
  var decodes = cap.decodeNs
  intervals.sort()
  decodes.sort()
  let frames = decodes.len
  let fps = float64(frames) / measuredS
  let mbps = float64(cap.wireBytes) / measuredS / 1e6
  let host = cleanField(if hostName.len > 0: hostName else: getEnv("HOSTNAME", "unknown"))
  let t = now().utc
  let timestamp = t.format("yyyy-MM-dd") & "T" & t.format("HH:mm:ss") & "Z"
  let row = join([
    timestamp,
    cleanField(gitSha),
    $gitDirty,
    host,
    "clock4k",
    $width,
    $height,
    fmt"{scale:.2f}",
    fmt"{measuredS:.3f}",
    "1",
    $frames,
    fmt"{fps:.2f}",
    fmt"{meanMs(intervals):.3f}",
    fmt"{percentileMs(intervals, 0.50):.3f}",
    fmt"{percentileMs(intervals, 0.95):.3f}",
    fmt"{percentileMs(intervals, 0.99):.3f}",
    fmt"{float64(intervals[^1]) / 1e6:.3f}",
    fmt"{meanMs(decodes):.3f}",
    fmt"{percentileMs(decodes, 0.95):.3f}",
    fmt"{float64(decodes[^1]) / 1e6:.3f}",
    $cap.wireBytes,
    fmt"{mbps:.3f}",
    $cap.pixelsReceived,
    $cap.rectsReceived,
    $cap.rawFrames,
    $cap.rleFrames,
    $cap.seqFirst,
    $cap.seqLast,
    $cap.seqGaps,
    $cap.configCount,
    $cap.canvasW,
    $cap.canvasH,
    $cap.recvCounts[ord(mkHello)],
    $cap.recvCounts[ord(mkConfigure)],
    $cap.recvCounts[ord(mkCursor)],
    $cap.recvCounts[ord(mkBye)],
    $cap.recvCounts[ord(mkEditorState)],
    $cap.sentCounts[ord(mkHello)],
    $cap.sentCounts[ord(mkViewport)],
    $cap.sentCounts[ord(mkFocus)],
    $cap.sentCounts[ord(mkAck)],
    $cap.sentCounts[ord(mkQuit)],
    $perfFlag,
    "0",
    "0.000",
    "0.000",
    "0.000",
    "0.000",
    "0.000"
  ], ",")

  if csvPath.len > 0:
    let needsHeader = not fileExists(csvPath) or getFileSize(csvPath) == 0
    let parent = parentDir(csvPath)
    if parent.len > 0:
      createDir(parent)
    var f = open(csvPath, fmAppend)
    defer: close(f)
    if needsHeader:
      f.writeLine(csvHeader)
    f.writeLine(row)

  stdout.writeLine(fmt"benchCapture: {frames} frames in {measuredS:.3f}s = {fps:.2f} fps, interval p50/p95 {percentileMs(intervals, 0.50):.3f}/{percentileMs(intervals, 0.95):.3f} ms, decode mean {meanMs(decodes):.3f} ms, wire {mbps:.3f} MB/s, seq gaps {cap.seqGaps}")
  stdout.writeLine(fmt"benchCapture: stateful events (measured window) in: hello={cap.recvCounts[ord(mkHello)]} configure={cap.recvCounts[ord(mkConfigure)]} cursor={cap.recvCounts[ord(mkCursor)]} bye={cap.recvCounts[ord(mkBye)]} editorState={cap.recvCounts[ord(mkEditorState)]}; out: hello={cap.sentCounts[ord(mkHello)]} viewport={cap.sentCounts[ord(mkViewport)]} focus={cap.sentCounts[ord(mkFocus)]} ack={cap.sentCounts[ord(mkAck)]} quit={cap.sentCounts[ord(mkQuit)]}")
  if eventsPath.len > 0:
    stdout.writeLine("benchCapture: stateful event log: ", eventsPath)
  if csvPath.len > 0:
    stdout.writeLine("benchCapture: appended row to ", csvPath)

when isMainModule:
  main()
