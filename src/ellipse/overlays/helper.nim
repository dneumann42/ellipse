import std/[atomics, monotimes, options, times]
import sdl3
import ../input/sdlWidgetInput
import ../platform/[cursors, layershell, video]
import ../streaming/inputWire
import ../ui/widgets/context
import ./[native, types, wire]
when defined(linux):
  import std/os
  import ../platform/wayland/swayGeometry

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
      var header: array[headerSize, byte]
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
      if packet.get.kind == mkQuit: break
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
    send(statusPacket(OverlayStatus(placement: overlayFailed, detail: $getError())))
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
  defer:
    destroyCursors()
    if texture != nil: destroyTexture(texture)
    if renderer != nil: destroyRenderer(renderer)
    native.close()
  while true:
    var pending = messages.tryRecv()
    while pending.dataAvailable:
      let message = move(pending.msg)
      case message.kind
      of mkQuit: return
      of mkConfigure:
        let spec = decodeSpec(message)
        if native.window == nil:
          native = createNativeOverlay(spec)
          if native.status.placement != overlayFailed:
            renderer = createRenderer(native.window, nil)
            if renderer == nil:
              native.status = OverlayStatus(placement: overlayFailed, detail: $getError())
            else:
              activateCursors()
              if not spec.passThrough: discard startTextInput(native.window)
        else:
          discard updateNativeOverlay(native, spec)
        current = spec
        send(statusPacket(native.status))
        if native.status.placement == overlayFailed: return
      of mkFrame:
        if renderer == nil: raise newException(StreamError, "Overlay frame arrived before configuration")
        let frame = decodePixels(message)
        let (w, h) = (cint(frame.rects[0].w), cint(frame.rects[0].h))
        if texture == nil or (w, h) != (textureW, textureH):
          if texture != nil: destroyTexture(texture)
          texture = createTexture(renderer, PIXELFORMAT_RGBA32, TEXTUREACCESS_STREAMING, w, h)
          if texture == nil: raise newException(StreamError, $getError())
          discard setTextureBlendMode(texture, BLENDMODE_NONE)
          (textureW, textureH) = (w, h)
        if not updateTexture(texture, nil, unsafeAddr frame.pixels[0], w * 4):
          raise newException(StreamError, $getError())
        if not visible:
          if not native.showNativeOverlay(current):
            let error = if native.status.detail.len > 0: native.status.detail else: $getError()
            raise newException(StreamError, error)
          send(statusPacket(native.status))
          visible = true
          shownAt = getMonoTime()
        dirty = true
      of mkWindowAction:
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
          of "dragstart":
            when defined(linux):
              discard native.beginWindowDrag()
          else: discard
      of mkCursor:
        let style = decodeCursor(message.payload)
        if style.kind <= uint8(ord(high(CursorKind))):
          cursor = CursorKind(style.kind)
          setNativeCursor(cursor)
      else: raise newException(StreamError, "Unexpected overlay control message")
      pending = messages.tryRecv()
    if pipeClosed.load(): return
    if dirty and visible:
      if not renderTexture(renderer, texture, nil, nil) or not renderPresent(renderer):
        raise newException(StreamError, $getError())
      dirty = false
      when defined(linux):
        if native.swayWindow and not native.swayPlaced:
          native.swayPlaced = true
          discard swayPositionWindow(native, current)
          send(statusPacket(native.status))
          if native.status.placement == overlayFailed: return
    var event: Event
    if waitEventTimeout(event, 8):
      while true:
        if native.window != nil:
          if event.isDisplayChange:
            let monitor = selectMonitor(overlayMonitors(), native.monitor.id)
            if monitor.id.len == 0:
              send(statusPacket(OverlayStatus(placement: overlayFailed,
                detail: "The overlay monitor was disconnected")))
              return
            if monitor != native.monitor:
              native.monitor = monitor
              let positioned = native.updateNativeOverlay(current)
              send(statusPacket(native.status))
              if not positioned: return
          let windowId = getWindowID(native.window)
          case event.type
          of EVENT_QUIT, EVENT_WINDOW_CLOSE_REQUESTED:
            send(encodeMessage(mkBye, 0, encodeText("close")))
            return
          of EVENT_WINDOW_FOCUS_GAINED:
            wasFocused = true
            send(encodeMessage(mkFocus, 0,
              encodeFocus(FocusMsg(windowFocused: true, viewFocused: true, pointerInside: true))))
          of EVENT_WINDOW_FOCUS_LOST:
            # A gain/loss pair right at map time is spurious on some
            # compositors (the layer surface is briefly reported focused
            # while the parent dialog keeps keyboard focus). Only treat
            # focus loss as dismissal once focus was really held.
            if wasFocused and not current.modal and not current.windowed and
                getMonoTime() - shownAt >= initDuration(milliseconds = 750):
              send(encodeMessage(mkBye, 0, encodeText("outside")))
              return
            input.held = false
            input.middleHeld = false
            send(encodeMessage(mkFocus, 0, encodeFocus(FocusMsg())))
          of EVENT_WINDOW_MOUSE_LEAVE:
            input.pointer = vec2(-1, -1)
            clearGuiEdges(input)
            send(encodeMessage(mkInput, 0, encodeInput(inputToWire(input))))
          of EVENT_WINDOW_MOUSE_ENTER:
            setNativeCursor(cursor)
          of EVENT_WINDOW_ENTER_FULLSCREEN:
            fullscreenOn = true
          of EVENT_WINDOW_LEAVE_FULLSCREEN:
            fullscreenOn = false
          of EVENT_WINDOW_EXPOSED, EVENT_WINDOW_PIXEL_SIZE_CHANGED:
            dirty = true
          else:
            when defined(linux):
              if event.type == EVENT_MOUSE_MOTION and isDragActive():
                discard dragMotion(event.motion.xrel, event.motion.yrel)
              elif event.type == EVENT_MOUSE_BUTTON_UP:
                dragEnd()
            if not current.passThrough and applySdlEvent(input, event, windowId):
              var width, height: cint
              if getWindowSize(native.window, width, height) and width > 0 and height > 0:
                let scale = vec2(1'f32 / width.float32, 1'f32 / height.float32)
                var packet = input
                packet.pointer = input.pointer * scale
                if packet.pressed.isSome: packet.pressed = some(input.pressed.get * scale)
                if packet.pointerReleased.isSome: packet.pointerReleased = some(input.pointerReleased.get * scale)
                send(encodeMessage(mkInput, 0, encodeInput(inputToWire(packet))))
              clearGuiEdges(input)
        if not pollEvent(event): break
    if native.layer.layerClosed:
      send(encodeMessage(mkBye, 0, encodeText("close")))
      return
    if native.layer != nil: discard native.layer.takeLayerSize()

when isMainModule:
  try:
    run()
  except CatchableError as error:
    try:
      send(statusPacket(OverlayStatus(placement: overlayFailed, detail: error.msg)))
    except IOError:
      discard
    quit(QuitFailure)
