import std/[deques, monotimes, options, os, times]
import sdl3
import ./[types, wire]

type
  OverlayProcess* = ref object
    child: sdl3.Process
    inputPipe, outputPipe: IOStream
    decoder: FrameDecoder
    sending, nextFrame: seq[byte]
    sent: int
    hello: bool
    deadline, closeDeadline: MonoTime
    stopRequested, quitSent: bool
    inputs*: Deque[InputMsg]
    focus*: Option[bool]
    status*: OverlayStatus
    dismissReason*: string
    cursor, sentCursor: int
    pid*: int ## helper process id (Sway geometry lookup by pid)
    pendingActions: seq[string]

const
  StartupTimeout = initDuration(seconds = 3)
  ShutdownTimeout = initDuration(milliseconds = 250)
  IoChunk = 65536
  MaxInputQueue = 128

proc publish(process: OverlayProcess; status: OverlayStatus) =
  process.status = status

proc release(process: OverlayProcess) =
  if process.child == nil: return
  var code: cint
  if not waitProcess(process.child, false, code):
    if killProcess(process.child, true):
      discard waitProcess(process.child, true, code)
  destroyProcess(process.child)
  process.child = nil

proc stop*(process: OverlayProcess) =
  if process != nil: process.release()

proc alive*(process: OverlayProcess): bool =
  process != nil and process.child != nil

proc fail(process: OverlayProcess; message: string) =
  process.publish(OverlayStatus(placement: OverlayPlacement.Failed, detail: message))
  process.dismissReason = "external-error"
  process.release()

proc findOverlayHelper*(): string =
  ## locate the ellipse-overlay helper: ELLIPSE_OVERLAY_HELPER env
  ## override, else next to the executable, else the repo-root bin/
  ## relative to an app-local exe dir (apps/<app>/bin/../../bin),
  ## else ./bin or ./ from the working directory. Falls back to the
  ## exe-dir path so failure messages name the expected location.
  let envPath = getEnv("ELLIPSE_OVERLAY_HELPER")
  if envPath.len > 0:
    return envPath
  let exe = addFileExt("ellipse-overlay", ExeExt)
  let exeDir = getAppDir()
  ## walk up from the exe dir: covers exe beside helper, apps/<app>/bin
  ## (repo bin is three levels up), and repo bin/ layouts generally
  var dir = exeDir
  for _ in 0 ..< 5:
    for cand in [dir / exe, dir / "bin" / exe]:
      if fileExists(cand):
        return cand
    let parent = dir / ".."
    if parent == dir: break
    dir = parent
  for cand in [getCurrentDir() / "bin" / exe, getCurrentDir() / exe]:
    if fileExists(cand):
      return cand
  exeDir / exe

proc launchOverlay*(): OverlayProcess =
  result = OverlayProcess(status: OverlayStatus(placement: OverlayPlacement.Pending),
    inputs: initDeque[InputMsg](), sentCursor: -1, deadline: getMonoTime() + StartupTimeout)
  let helper = findOverlayHelper()
  if not helper.isAbsolute or not fileExists(helper):
    result.fail("Ellipse overlay helper was not found at " & helper)
    return
  var args = [helper.cstring, nil]
  when defined(windows):
    let properties = createProperties()
    if properties != 0:
      defer: destroyProperties(properties)
      discard setPointerProperty(properties, PROP_PROCESS_CREATE_ARGS_POINTER, addr args[0])
      discard setNumberProperty(properties, PROP_PROCESS_CREATE_STDIN_NUMBER, ord(PROCESS_STDIO_APP))
      discard setNumberProperty(properties, PROP_PROCESS_CREATE_STDOUT_NUMBER, ord(PROCESS_STDIO_APP))
      discard setBooleanProperty(properties, PROP_PROCESS_CREATE_BACKGROUND_BOOLEAN, true)
      result.child = createProcessWithProperties(properties)
  else:
    result.child = createProcess(addr args[0], true)
  if result.child == nil:
    result.fail("Could not start the Ellipse overlay helper: " & $getError())
    return
  let props = getProcessProperties(result.child)
  if props != 0:
    result.pid = int(getNumberProperty(props, PROP_PROCESS_PID_NUMBER, 0))
  result.inputPipe = getProcessInput(result.child)
  result.outputPipe = getProcessOutput(result.child)
  if result.inputPipe == nil or result.outputPipe == nil:
    result.fail("Could not connect to the Ellipse overlay helper")

proc queueFrame*(process: OverlayProcess; spec: OverlayWindowSpec; configure: bool;
                 frame: sink seq[byte]) =
  if not process.alive or process.stopRequested: return
  if configure:
    # A Replacement frame must keep any configuration it depends on.
    process.nextFrame = command(spec)
    process.nextFrame.add frame
  elif process.nextFrame.len == 0:
    process.nextFrame = move(frame)

proc frameQueued*(process: OverlayProcess): bool =
  process.nextFrame.len > 0 or (process.sent < process.sending.len)

proc queueWindowAction*(process: OverlayProcess; action: string) =
  if process == nil or not process.alive or process.stopRequested: return
  process.pendingActions.add action

proc queueCursor*(process: OverlayProcess; kind: int) =
  process.cursor = kind

proc requestStop*(process: OverlayProcess) =
  if not process.alive or process.stopRequested: return
  process.stopRequested = true
  process.closeDeadline = getMonoTime() + ShutdownTimeout
  process.nextFrame.setLen(0)

proc plainMotion(input: InputMsg): bool =
  not input.hasPressed and not input.hasReleased and
    input.pressedButton == 0 and input.releasedButton == 0 and
    input.keys.len == 0 and input.released.len == 0 and input.wheelX == 0 and input.wheelY == 0

proc receive(process: OverlayProcess; message: WireMessage) =
  if not process.hello:
    message.checkHello()
    process.hello = true
    return
  case message.kind
  of Configure:
    let status = message.decodeStatus()
    if status.placement == OverlayPlacement.Failed: process.fail(status.detail)
    elif status.placement in {OverlayPlacement.Positioned, OverlayPlacement.LayerAnchored, OverlayPlacement.CompositorPlaced}:
      process.publish(status)
    else: raise newException(StreamError, "Invalid overlay status")
  of Bye:
    let reason = decodeText(message.payload)
    process.publish(OverlayStatus(placement: OverlayPlacement.Closed))
    process.dismissReason = if reason == "outside": "backdrop" else: "close"
    process.release()
  of Focus:
    process.focus = some(decodeFocus(message.payload).windowFocused)
  of Input:
    let input = decodeInput(message.payload)
    if process.inputs.len > 0 and input.plainMotion and process.inputs.peekLast.plainMotion and
        input.held == process.inputs.peekLast.held and input.middleHeld == process.inputs.peekLast.middleHeld:
      discard process.inputs.popLast()
    if process.inputs.len >= MaxInputQueue:
      raise newException(StreamError, "Ellipse overlay input queue is full")
    process.inputs.addLast(input)
  else:
    raise newException(StreamError, "Unexpected message from Ellipse overlay")

proc poll*(process: OverlayProcess) =
  if not process.alive: return
  try:
    var chunk: array[IoChunk, byte]
    for _ in 0 ..< 8:
      let count = int(readIO(process.outputPipe, addr chunk[0], chunk.len.csize_t))
      if count == 0: break
      process.decoder.feed(chunk.toOpenArray(0, count - 1))
      while process.alive:
        let message = process.decoder.tryTake()
        if message.isNone: break
        process.receive(message.get)
      if not process.alive: return
    var code: cint
    if waitProcess(process.child, false, code):
      if process.stopRequested: process.release()
      else: process.fail("Ellipse overlay exited before closing (status " & $code & ")")
      return
    let now = getMonoTime()
    if process.stopRequested and now >= process.closeDeadline:
      process.release()
      return
    if process.status.placement == OverlayPlacement.Pending and now >= process.deadline and not process.stopRequested:
      process.fail("Ellipse overlay did not open in time")
      return
    if not process.hello: return
    if process.sending.len == process.sent:
      process.sending.setLen(0)
      process.sent = 0
      if process.stopRequested:
        if process.quitSent: return
        process.sending = encodeMessage(MessageKind.Quit, 0, [])
        process.quitSent = true
      elif process.pendingActions.len > 0:
        process.sending = windowActionPacket(process.pendingActions[0])
        process.pendingActions.delete(0)
      elif process.nextFrame.len > 0:
        process.sending = move(process.nextFrame)
      elif process.cursor != process.sentCursor:
        process.sending = encodeMessage(MessageKind.Cursor, 0, encodeCursor(uint8(process.cursor), true))
        process.sentCursor = process.cursor
    for _ in 0 ..< 16:
      let available = min(IoChunk, process.sending.len - process.sent)
      if available <= 0: break
      let count = int(writeIO(process.inputPipe, addr process.sending[process.sent], available.csize_t))
      if count == 0:
        if getIOStatus(process.inputPipe) != IO_STATUS_NOT_READY and not process.stopRequested:
          process.fail("Ellipse overlay pipe closed while sending a frame")
        break
      process.sent += count
  except CatchableError as error:
    process.fail(error.msg)
