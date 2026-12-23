## Present the helper's CPU-side RGBA frames without blocking on a GPU swap.
## SDL owns the toplevel, input and surface scaling. This module only attaches
## buffers to the SDL surface and reuses them after the compositor releases them.
import std/[os, posix]
import sdl3
import ../wayland/client

type
  ShmBuffer = object
    pool, buffer: ptr WlProxy
    pixels: pointer
    capacity: int
    w, h: cint
    fmt: uint32
    busy: bool

  OverlayShm* = ref object
    display: ptr WlDisplay
    surface, shm: ptr WlProxy
    buffers: array[3, ShmBuffer]

var
  shmInterface {.importc: "wl_shm_interface", header: "<wayland-client.h>".}: WlInterface
  poolInterface {.importc: "wl_shm_pool_interface", header: "<wayland-client.h>".}: WlInterface
  bufferInterface {.importc: "wl_buffer_interface", header: "<wayland-client.h>".}: WlInterface

proc onFormat(data: pointer; shm: ptr WlProxy; format: uint32) {.cdecl.} = discard

var shmListener = [cast[pointer](onFormat)]

proc onGlobal(data: pointer; registry: ptr WlProxy; name: uint32;
              iface: cstring; version: uint32) {.cdecl.} =
  if iface != nil and $iface == "wl_shm":
    let presenter = cast[OverlayShm](data)
    presenter.shm = bindGlobal(registry, name, addr shmInterface, 1)
    discard addListener(presenter.shm, addr shmListener, nil)

proc onGlobalRemove(data: pointer; registry: ptr WlProxy; name: uint32) {.cdecl.} =
  discard

var registryListener = WlRegistryListener(global: onGlobal, globalRemove: onGlobalRemove)

proc createOverlayShm*(window: Window): OverlayShm =
  let properties = getWindowProperties(window)
  let display = cast[ptr WlDisplay](getPointerProperty(properties,
    PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil))
  let surface = cast[ptr WlProxy](getPointerProperty(properties,
    PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil))
  if display == nil or surface == nil: return nil
  let registry = displayRegistry(display)
  if registry == nil: return nil
  defer: destroyProxy(registry)
  let presenter = OverlayShm(display: display, surface: surface)
  if addListener(registry, addr registryListener, cast[pointer](presenter)) and
      displayRoundtrip(display) and presenter.shm != nil:
    return presenter
  destroyProxy(presenter.shm)

proc onRelease(data: pointer; buffer: ptr WlProxy) {.cdecl.} =
  cast[ptr ShmBuffer](data).busy = false

var bufferListener = [cast[pointer](onRelease)]

proc closeBuffer(slot: var ShmBuffer) =
  marshal(slot.buffer, 0, [])
  destroyProxy(slot.buffer)
  marshal(slot.pool, 1, [])
  destroyProxy(slot.pool)
  if slot.pixels != nil: discard munmap(slot.pixels, slot.capacity)
  slot = ShmBuffer()

proc close*(presenter: OverlayShm) =
  if presenter == nil: return
  for slot in presenter.buffers.mitems:
    slot.closeBuffer()
  destroyProxy(presenter.shm)

proc prepareBuffer(presenter: OverlayShm; slot: var ShmBuffer; w, h: cint;
                     format: uint32) =
  ## format 1 = XRGB8888 (opaque helpers), 0 = ARGB8888 (transparent
  ## surfaces present their alpha straight through to the compositor).
  let bytes = int64(w) * int64(h) * 4
  if bytes > high(cint):
    raise newException(IOError, "Wayland overlay buffer is too large")
  if bytes > slot.capacity:
    slot.closeBuffer()
    let capacity = int(min(int64(high(cint)), bytes + bytes div 4))
    var path = getTempDir() / "ellipse-overlay-XXXXXX"
    let fd = mkstemp(path.cstring)
    if fd < 0: raiseOSError(osLastError())
    defer: discard posix.close(fd)
    if unlink(path.cstring) != 0 or ftruncate(fd, Off(capacity)) != 0:
      raiseOSError(osLastError())
    let mapping = mmap(nil, capacity, PROT_READ or PROT_WRITE, MAP_SHARED, fd, 0)
    if mapping == MAP_FAILED: raiseOSError(osLastError())
    slot.pixels = mapping
    slot.capacity = capacity
    slot.pool = marshalConstructor(presenter.shm, 0, addr poolInterface,
      [argNewId(), argFd(fd), argInt(cint(capacity))])
    if slot.pool == nil:
      raise newException(IOError, "Could not allocate the Wayland overlay buffer pool")
  elif slot.buffer != nil and ((w, h) != (slot.w, slot.h) or
      slot.fmt != format):
    marshal(slot.buffer, 0, [])
    destroyProxy(slot.buffer)
    slot.buffer = nil
  slot.buffer = marshalConstructor(slot.pool, 0, addr bufferInterface,
    [argNewId(), argInt(0), argInt(w), argInt(h), argInt(w * 4),
     argUint(format)])
  if not addListener(slot.buffer, addr bufferListener, addr slot):
    raise newException(IOError, "Could not create a Wayland overlay buffer")
  (slot.w, slot.h, slot.fmt) = (w, h, format)

proc presentWithFormat(presenter: OverlayShm; window: Window;
                        pixels: openArray[byte]; sourceW, sourceH: cint;
                        format: uint32; dstFormat: PixelFormat;
                        blend: BlendMode): bool =
  var w, h: cint
  if presenter == nil or
      not getWindowSizeInPixels(window, w, h) or w <= 0 or h <= 0:
    return false
  for slot in presenter.buffers.mitems:
    if slot.busy: continue
    if slot.buffer == nil or (w, h) != (slot.w, slot.h) or
        slot.fmt != format:
      presenter.prepareBuffer(slot, w, h, format)
    let src = createSurfaceFrom(sourceW, sourceH, PIXELFORMAT_RGBA32,
      unsafeAddr pixels[0], sourceW * 4)
    if src == nil: raise newException(IOError, $getError())
    defer: destroySurface(src)
    let dst = createSurfaceFrom(w, h, dstFormat, slot.pixels, w * 4)
    if dst == nil: raise newException(IOError, $getError())
    defer: destroySurface(dst)
    if not setSurfaceBlendMode(src, blend):
      raise newException(IOError, $getError())
    # Blend-mode blits composite over the destination: clear the
    # reused buffer first or previous frames ghost through
    # wherever the new frame moved (the opaque path uses
    # BLENDMODE_NONE replace and never noticed).
    if not fillSurfaceRect(dst, nil, 0):
      raise newException(IOError, $getError())
    # canvas textures are rounded-up supersets of the window (damage
    # canvas Target sizing): crop the top-left window-sized region at
    # 1:1 (shm mode always paints at canvasPixelScale 1) instead of
    # scaling the whole canvas into the buffer
    var srcrect: Rect
    srcrect.x = 0; srcrect.y = 0
    srcrect.w = min(sourceW, w); srcrect.h = min(sourceH, h)
    if not blitSurfaceScaled(src, addr srcrect, dst, nil, SCALEMODE_LINEAR):
      raise newException(IOError, $getError())
    slot.busy = true
    marshal(presenter.surface, 1, [argObject(slot.buffer), argInt(0), argInt(0)])
    marshal(presenter.surface, 2, [argInt(0), argInt(0), argInt(high(cint)), argInt(high(cint))])
    presenter.surface.surfaceCommit()
    discard flushDisplay(presenter.display)
    return true
  false

proc busyCount*(presenter: OverlayShm): int =
  if presenter == nil: return -1
  for slot in presenter.buffers:
    if slot.busy: inc result

proc present*(presenter: OverlayShm; window: Window; pixels: openArray[byte];
              sourceW, sourceH: cint): bool =
  ## Opaque present (XRGB8888): source alpha is dropped.
  presenter.presentWithFormat(window, pixels, sourceW, sourceH, 1'u32,
                              PIXELFORMAT_XRGB8888, BLENDMODE_NONE)

proc presentArgb*(presenter: OverlayShm; window: Window;
                  pixels: openArray[byte]; sourceW, sourceH: cint): bool =
  ## Alpha-preserving present (ARGB8888, premultiplied by the SDL
  ## blit) for transparent surfaces: zero-alpha pixels show
  ## whatever is behind the surface on the compositor.
  presenter.presentWithFormat(window, pixels, sourceW, sourceH, 0'u32,
                                PIXELFORMAT_ARGB8888, BLENDMODE_BLEND)
