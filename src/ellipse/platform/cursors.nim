## SDL3 system-cursor host side: maps the runtime's platform-neutral
## CursorKind (declared by widgets, resolved by hit-testing) onto
## SDL_CreateSystemCursor shapes, so the same declarations get native
## cursors on every platform SDL3 supports (Win32, macOS, Wayland
## cursor themes, ...). Shapes a driver can't provide fall back to the
## default cursor. SDL3 has one global cursor, which matches ellipse's
## one window per application.
##
## Used by both hosts (guiPlugin and the Owl embedder host): call
## activateCursors once the window exists, syncCursor after routing
## input and after presenting a frame, cursorPointerEntered/Left on
## window mouse enter/leave, and destroyCursors on shutdown.

import sdl3
import ../ui/widgets/context

var
  cursorsActive = false
  cache: array[CursorKind, Cursor]
  tried: array[CursorKind, bool]
  appliedKind = ckDefault
  appliedValid = false
  pointerOutside = false

proc sdlCursor(kind: CursorKind): Cursor =
  if kind == ckDefault:
    return getDefaultCursor()
  result = cache[kind]
  if result != nil or tried[kind]:
    if result == nil: result = getDefaultCursor()
    return
  tried[kind] = true
  let shape = case kind
    of ckDefault: SYSTEM_CURSOR_DEFAULT
    of ckPointer: SYSTEM_CURSOR_POINTER
    of ckText: SYSTEM_CURSOR_TEXT
    of ckCrosshair: SYSTEM_CURSOR_CROSSHAIR
    of ckWait: SYSTEM_CURSOR_WAIT
    of ckProgress: SYSTEM_CURSOR_PROGRESS
    of ckMove: SYSTEM_CURSOR_MOVE
    of ckNotAllowed: SYSTEM_CURSOR_NOT_ALLOWED
    of ckNwseResize: SYSTEM_CURSOR_NWSE_RESIZE
    of ckNeswResize: SYSTEM_CURSOR_NESW_RESIZE
    of ckEwResize: SYSTEM_CURSOR_EW_RESIZE
    of ckNsResize: SYSTEM_CURSOR_NS_RESIZE
    of ckNwResize: SYSTEM_CURSOR_NW_RESIZE
    of ckNResize: SYSTEM_CURSOR_N_RESIZE
    of ckNeResize: SYSTEM_CURSOR_NE_RESIZE
    of ckEResize: SYSTEM_CURSOR_E_RESIZE
    of ckSeResize: SYSTEM_CURSOR_SE_RESIZE
    of ckSResize: SYSTEM_CURSOR_S_RESIZE
    of ckSwResize: SYSTEM_CURSOR_SW_RESIZE
    of ckWResize: SYSTEM_CURSOR_W_RESIZE
  result = createSystemCursor(shape)
  if result == nil:
    result = getDefaultCursor()
  else:
    cache[kind] = result

proc applyKind(kind: CursorKind) =
  if appliedValid and appliedKind == kind: return
  let cursor = sdlCursor(kind)
  if cursor == nil: return
  discard setCursor(cursor)
  appliedKind = kind
  appliedValid = true

proc activateCursors*() =
  cursorsActive = true
  pointerOutside = false
  appliedValid = false

proc syncCursor*(ui: var WidgetUi) =
  ## drag-capture cursor wins, else the hit-tested declaration
  if not cursorsActive: return
  if ui.externalOverlays.inputSurface != WidgetId(): return
  if pointerOutside:
    applyKind(ckDefault)
    return
  let held = ui.dragCursorHeld()
  applyKind(if held.isSome: held.get else: ui.gui.runtime.currentCursor())

proc cursorPointerEntered*() =
  pointerOutside = false
  appliedValid = false

proc cursorPointerLeft*() =
  pointerOutside = true
  if cursorsActive: applyKind(ckDefault)

proc destroyCursors*() =
  if not cursorsActive and not appliedValid: return
  cursorsActive = false
  pointerOutside = false
  appliedValid = false
  let fallback = getDefaultCursor()
  if fallback != nil and appliedKind != ckDefault:
    discard setCursor(fallback)
  for kind in low(CursorKind) .. high(CursorKind):
    if cache[kind] != nil:
      destroyCursor(cache[kind])
      cache[kind] = nil
    tried[kind] = false
  appliedKind = ckDefault

proc setNativeCursor*(kind: CursorKind) =
  applyKind(kind)
