import std/[atomics, monotimes, options, times]
import sdl3
import ../input/sdlWidgetInput
import ../platform/[cursors, video]
when defined(windows):
  import ../platform/layershellStub
else:
  import ../platform/layershell
import ../streaming/inputWire
import ../ui/widgets/context
import ./[types, wire]
when defined(windows):
  import ./nativeStub
else:
  import ./native
when defined(linux):
  import std/os
  import ../platform/wayland/swayGeometry
  import ./waylandShm

var
  messages: Channel[WireMessage]
  pipeClosed: Atomic[bool]

when defined(windows):
  {.emit: """
  #include <fcntl.h>
  #include <io.h>
  #include <stdio.h>
  #include <windows.h>
  static void ellipseOverlayBinaryPipes(void) {
    _setmode(_fileno(stdout), _O_BINARY);
  }
  static int ellipseOverlayRead(void *buffer, int size) {
    DWORD count = 0;
    return ReadFile(GetStdHandle(STD_INPUT_HANDLE), buffer, (DWORD)size, &count, NULL)
      ? (int)count : 0;
  }
  """.}
  proc binaryPipes() {.importc: "ellipseOverlayBinaryPipes", nodecl.}
else:
  {.emit: """
  #include <errno.h>
  #include <unistd.h>
  static int ellipseOverlayRead(void *buffer, int size) {
    ssize_t count;
    do {
      count = read(STDIN_FILENO, buffer, (size_t)size);
    } while (count < 0 && errno == EINTR);
    return count > 0 ? (int)count : 0;
  }
  """.}

proc readPipe(buffer: pointer; size: cint): cint {.importc: "ellipseOverlayRead", nodecl.}

proc readFully(bytes: var openArray[byte]): bool =
  var offset = 0
  while offset < bytes.len:
    let count = readPipe(addr bytes[offset], cint(bytes.len - offset))
    if count == 0: return false
    offset += count
  true

proc readCommands() {.thread.} =
  try:
    var decoder: FrameDecoder
    while true:
      var header: array[HeaderSize, byte]
      if not readFully(header): break
      decoder.feed(header)
      var packet = decoder.tryTake()
      if packet.isNone:
        let size = int(uint32(header[16]) or (uint32(header[17]) shl 8) or
          (uint32(header[18]) shl 16) or (uint32(header[19]) shl 24))
        var payload = newSeq[byte](size)
        if not readFully(payload): break
        decoder.feed(payload)
        packet = decoder.tryTake()
      if packet.isNone: break
      messages.send(packet.get)
      if packet.get.kind == MessageKind.Quit: break
  except CatchableError:
    discard
  finally:
    pipeClosed.store(true)

proc send(packet: openArray[byte]) =
  if stdout.writeBuffer(unsafeAddr packet[0], packet.len) != packet.len:
    raise newException(IOError, "Overlay parent pipe closed")
  stdout.flushFile()

proc run() =
  when defined(windows): binaryPipes()
  if not initEllipseVideo():
    send(hello())
    send(statusPacket(OverlayStatus(placement: OverlayPlacement.Failed, detail: $getError())))
    return
  defer: sdl3.quit()
  messages.open(2)
  var reader: Thread[void]
  createThread(reader, readCommands)
  # The helper is a process entry point. EOF or returning from run ends the
  # stdin reader with the process, including when the window closes first.
  send(hello())
  var
    native: NativeOverlay
    current: OverlayWindowSpec
    renderer: Renderer
    texture: Texture
    textureW, textureH: cint
    visible, dirty, wasFocused, fullscreenOn: bool
    shownAt: MonoTime
    input: WidgetInput
    cursor: CursorKind
    monitors: seq[OverlayMonitor]
    occupiedMonitor: string
  when defined(linux):
    var shm: OverlayShm
    var pixels: seq[byte]
  defer:
    destroyCursors()
    if texture != nil: destroyTexture(texture)
    if renderer != nil: destroyRenderer(renderer)
    when defined(linux):
      shm.close()
    native.close()
  proc reportStatus() =
    native.status.monitor = occupiedMonitor
    send(statusPacket(native.status))

  proc detectMonitor(): bool =
    let monitor = if native.layer == nil: parentMonitor(monitors, native.window)
                  else: native.monitor
    if monitor.id.len == 0 or monitor.id == occupiedMonitor: return false
    occupiedMonitor = monitor.id
    true

  while true:
    var pending = messages.tryRecv()
    while pending.dataAvailable:
      let message = move(pending.msg)
      case message.kind
      of Quit: return
      of Configure:
        var spec = decodeSpec(message)
        if native.window != nil and native.layer == nil and spec.fullscreen:
          var monitor = if occupiedMonitor.len > 0: selectMonitor(monitors, occupiedMonitor)
                        else: OverlayMonitor()
          if not current.fullscreen:
            # The compositor can move the pane just before the click
            # reaches the parent. Resolve the output again at the transition.
            let display = parentMonitor(monitors, native.window)
            if display.id.len > 0: monitor = display
            when defined(linux):
              if native.swayWindow:
                let geo = swayWindowGeometry(native.window)
                if geo.monitor.len > 0:
                  let output = selectMonitor(monitors, geo.monitor)
                  if output.id.len > 0: monitor = output
          if monitor.id.len > 0:
            occupiedMonitor = monitor.id
            if spec.monitor != monitor.id:
              let area = monitor.workArea()
              spec.monitor = monitor.id
              (spec.x, spec.y, spec.width, spec.height) = (area.x, area.y, area.w, area.h)
        when defined(linux):
          overlayDebug("MessageKind.Configure " & $spec.width & "x" & $spec.height &
            " @" & $spec.x & "," & $spec.y & " windowed=" & $spec.windowed &
            " resizable=" & $spec.resizable & " onTop=" & $spec.onTop &
            " existing=" & $(native.window != nil))
        # Hit-area changes only affect input. They must never move the
        # toplevel or reapply its initial size.
        current.drag = spec.drag
        if native.window != nil and current.title != spec.title:
          discard setWindowTitle(native.window, spec.title.cstring)
          current.title = spec.title
        if native.window == nil:
          monitors = overlayMonitors()
          native = createNativeOverlay(spec, monitors)
          if native.status.placement != OverlayPlacement.Failed:
            var hasRenderer = false
            when defined(linux):
              if spec.resizable and native.layer == nil:
                shm = createOverlayShm(native.window)
                hasRenderer = shm != nil
            if not hasRenderer:
              renderer = createRenderer(native.window, nil)
              hasRenderer = renderer != nil
            if not hasRenderer:
              native.status = OverlayStatus(placement: OverlayPlacement.Failed, detail: $getError())
            else:
              activateCursors()
              if not spec.passThrough: discard startTextInput(native.window)
              if native.layer == nil and not spec.passThrough:
                discard setWindowHitTest(native.window, nativeOverlayHitTest, addr current)
        elif current != spec:
          if spec.monitor != native.monitor.id:
            let monitor = selectMonitor(monitors, spec.monitor)
            if monitor.id.len == 0:
              send(statusPacket(OverlayStatus(placement: OverlayPlacement.Failed,
                detail: "Overlay monitor is unavailable")))
              return
            native.monitor = monitor
          discard updateNativeOverlay(native, spec, restoreFromFullscreen = current.fullscreen)
          if native.status.placement == OverlayPlacement.Positioned:
            occupiedMonitor = native.monitor.id
          native.status.width = 0
          native.status.height = 0
        else:
          pending = messages.tryRecv()
          continue
        current = spec
        reportStatus()
        if native.status.placement == OverlayPlacement.Failed: return
      of Frame:
        if native.window == nil: raise newException(StreamError, "Overlay frame arrived before configuration")
        var frame = decodePixels(message)
        let (w, h) = (cint(frame.rects[0].w), cint(frame.rects[0].h))
        when defined(linux):
          if shm != nil: pixels = move(frame.pixels)
        if renderer != nil:
          if texture == nil or (w, h) != (textureW, textureH):
            if texture != nil: destroyTexture(texture)
            texture = createTexture(renderer, PIXELFORMAT_RGBA32, TEXTUREACCESS_STREAMING, w, h)
            if texture == nil: raise newException(StreamError, $getError())
            discard setTextureBlendMode(texture, BLENDMODE_NONE)
          if not updateTexture(texture, nil, unsafeAddr frame.pixels[0], w * 4):
            raise newException(StreamError, $getError())
        (textureW, textureH) = (w, h)
        if not visible:
          if not native.showNativeOverlay(current):
            let error = if native.status.detail.len > 0: native.status.detail else: $getError()
            raise newException(StreamError, error)
          var lw, lh: cint
          if not current.fullscreen and getWindowSize(native.window, lw, lh) and lw > 0 and lh > 0:
            native.status.width = int32(lw)
            native.status.height = int32(lh)
          discard detectMonitor()
          reportStatus()
          visible = true
          shownAt = getMonoTime()
        dirty = true
      of WindowAction:
        let action = decodeWindowAction(message)
        if native.window != nil:
          case action
          of "minimize":
            when defined(linux):
              if swayCompositorAvailable():
                discard swayMoveToScratchpad(getCurrentProcessId())
              else:
                discard minimizeWindow(native.window)
            else:
              discard minimizeWindow(native.window)
          of "fullscreen":
            fullscreenOn = not fullscreenOn
            discard setWindowFullscreen(native.window, fullscreenOn)
          else: discard
      of Cursor:
        let style = decodeCursor(message.payload)
        if style.kind <= uint8(ord(high(CursorKind))):
          cursor = CursorKind(style.kind)
          setNativeCursor(cursor)
      else: raise newException(StreamError, "Unexpected overlay control message")
      pending = messages.tryRecv()
    if pipeClosed.load(): return
    if dirty and visible:
      ## stretch the last texture over the whole window: during a user
      ## resize drag the compositor size changes before the parent has
      ## re-rendered the panel at the new size
      dirty = false
      when defined(linux):
        if shm != nil:
          dirty = not shm.present(native.window, pixels, textureW, textureH)
      if renderer != nil:
        if not renderTexture(renderer, texture, nil, nil) or not renderPresent(renderer):
          raise newException(StreamError, $getError())
      when defined(linux):
        if not dirty and native.swayWindow and not native.swayPlaced:
          native.swayPlaced = true
          discard swayPositionWindow(native, current)
          if native.status.placement == OverlayPlacement.Positioned:
            occupiedMonitor = native.monitor.id
          if current.resizable and not current.fullscreen:
            var w, h: cint
            if getWindowSize(native.window, w, h):
              native.status.width = w
              native.status.height = h
          reportStatus()
          if native.status.placement == OverlayPlacement.Failed: return
    var event: Event
    var resized = false
    if waitEventTimeout(event, 8):
      for eventIndex in 0 ..< 128:
        if native.window != nil:
          if event.isDisplayChange:
            monitors = overlayMonitors()
            let monitor = selectMonitor(monitors, native.monitor.id)
            if monitor.id.len == 0:
              send(statusPacket(OverlayStatus(placement: OverlayPlacement.Failed,
                detail: "The overlay monitor was disconnected")))
              return
            if monitor != native.monitor:
              native.monitor = monitor
              let positioned = if current.windowed and current.resizable and
                  not current.fullscreen: true
                else: native.updateNativeOverlay(current)
              discard detectMonitor()
              reportStatus()
              if not positioned: return
          let windowId = getWindowID(native.window)
          case event.type
          of EVENT_QUIT, EVENT_WINDOW_CLOSE_REQUESTED:
            when defined(linux):
              overlayDebug("close requested event=" & $event.type)
            send(encodeMessage(MessageKind.Bye, 0, encodeText("close")))
            return
          of EVENT_WINDOW_FOCUS_GAINED:
            wasFocused = true
            send(encodeMessage(MessageKind.Focus, 0,
              encodeFocus(FocusMsg(windowFocused: true, viewFocused: true, pointerInside: true))))
          of EVENT_WINDOW_FOCUS_LOST:
            # A gain/loss pair right at map time is spurious on some
            # compositors (the layer surface is briefly reported focused
            # while the parent dialog keeps keyboard focus). Only treat
            # focus loss as dismissal once focus was really held.
            if wasFocused and not current.modal and not current.windowed and
                getMonoTime() - shownAt >= initDuration(milliseconds = 750):
              send(encodeMessage(MessageKind.Bye, 0, encodeText("outside")))
              return
            input.held = false
            input.middleHeld = false
            send(encodeMessage(MessageKind.Focus, 0, encodeFocus(FocusMsg())))
          of EVENT_WINDOW_MOUSE_LEAVE:
            input.pointer = vec2(-1, -1)
            clearGuiEdges(input)
            send(encodeMessage(MessageKind.Input, 0, encodeInput(inputToWire(input))))
          of EVENT_WINDOW_MOUSE_ENTER:
            setNativeCursor(cursor)
          of EVENT_WINDOW_ENTER_FULLSCREEN:
            fullscreenOn = true
          of EVENT_WINDOW_LEAVE_FULLSCREEN:
            fullscreenOn = false
          of EVENT_WINDOW_DISPLAY_CHANGED:
            if visible and detectMonitor(): reportStatus()
          of EVENT_WINDOW_RESIZED:
            dirty = true
            resized = true
          of EVENT_WINDOW_EXPOSED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
            dirty = true
          else:
            if not current.passThrough and applySdlEvent(input, event, windowId):
              var width, height: cint
              if getWindowSize(native.window, width, height) and width > 0 and height > 0:
                let scale = vec2(1'f32 / width.float32, 1'f32 / height.float32)
                var packet = input
                packet.pointer = input.pointer * scale
                if packet.pressed.isSome: packet.pressed = some(input.pressed.get * scale)
                if packet.pointerReleased.isSome: packet.pointerReleased = some(input.pointerReleased.get * scale)
                send(encodeMessage(MessageKind.Input, 0, encodeInput(inputToWire(packet))))
              clearGuiEdges(input)
        if eventIndex == 127 or not pollEvent(event): break
    if resized and visible and current.resizable and not current.fullscreen:
      var w, h: cint
      if getWindowSize(native.window, w, h) and w > 0 and h > 0 and
          (w, h) != (native.status.width, native.status.height):
        native.status.width = w
        native.status.height = h
        reportStatus()
    ## No periodic polling: placement/resize are one-shot IPC commands
    ## at configure time; user resizes arrive as SDL configure events
    ## (EVENT_WINDOW_RESIZED above) on Wayland/Sway alike.
    if native.layer.layerClosed:
      send(encodeMessage(MessageKind.Bye, 0, encodeText("close")))
      return
    if native.layer != nil: discard native.layer.takeLayerSize()

when isMainModule:
  try:
    run()
  except CatchableError as error:
    try:
      send(statusPacket(OverlayStatus(placement: OverlayPlacement.Failed, detail: error.msg)))
    except IOError:
      discard
    quit(QuitFailure)
