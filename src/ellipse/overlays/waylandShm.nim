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

proc prepareBuffer(presenter: OverlayShm; slot: var ShmBuffer; w, h: cint) =
  const xrgb8888 = 1'u32 # required wl_shm format, even on compositors with no DMA-BUF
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
  else:
    marshal(slot.buffer, 0, [])
    destroyProxy(slot.buffer)
  slot.buffer = marshalConstructor(slot.pool, 0, addr bufferInterface,
    [argNewId(), argInt(0), argInt(w), argInt(h), argInt(w * 4), argUint(xrgb8888)])
  if not addListener(slot.buffer, addr bufferListener, addr slot):
    raise newException(IOError, "Could not create a Wayland overlay buffer")
  (slot.w, slot.h) = (w, h)

proc present*(presenter: OverlayShm; window: Window; pixels: openArray[byte];
              sourceW, sourceH: cint): bool =
  var w, h: cint
  if not getWindowSizeInPixels(window, w, h) or w <= 0 or h <= 0:
    return false
  for slot in presenter.buffers.mitems:
    if slot.busy: continue
    if slot.buffer == nil or (w, h) != (slot.w, slot.h):
      presenter.prepareBuffer(slot, w, h)
    let src = createSurfaceFrom(sourceW, sourceH, PIXELFORMAT_RGBA32,
      unsafeAddr pixels[0], sourceW * 4)
    if src == nil: raise newException(IOError, $getError())
    defer: destroySurface(src)
    let dst = createSurfaceFrom(w, h, PIXELFORMAT_XRGB8888, slot.pixels, w * 4)
    if dst == nil: raise newException(IOError, $getError())
    defer: destroySurface(dst)
    if not setSurfaceBlendMode(src, BLENDMODE_NONE) or
        not blitSurfaceScaled(src, nil, dst, nil, SCALEMODE_LINEAR):
      raise newException(IOError, $getError())
    slot.busy = true
    marshal(presenter.surface, 1, [argObject(slot.buffer), argInt(0), argInt(0)])
    marshal(presenter.surface, 2, [argInt(0), argInt(0), argInt(high(cint)), argInt(high(cint))])
    presenter.surface.surfaceCommit()
    discard flushDisplay(presenter.display)
    return true
