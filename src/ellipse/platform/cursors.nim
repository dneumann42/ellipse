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
  appliedKind = CursorKind.Default
  appliedValid = false
  pointerOutside = false

proc sdlCursor(kind: CursorKind): Cursor =
  if kind == CursorKind.Default:
    return getDefaultCursor()
  result = cache[kind]
  if result != nil or tried[kind]:
    if result == nil: result = getDefaultCursor()
    return
  tried[kind] = true
  let shape = case kind
    of Default: SYSTEM_CURSOR_DEFAULT
    of Pointer: SYSTEM_CURSOR_POINTER
    of Text: SYSTEM_CURSOR_TEXT
    of Crosshair: SYSTEM_CURSOR_CROSSHAIR
    of Wait: SYSTEM_CURSOR_WAIT
    of Progress: SYSTEM_CURSOR_PROGRESS
    of Move: SYSTEM_CURSOR_MOVE
    of NotAllowed: SYSTEM_CURSOR_NOT_ALLOWED
    of NwseResize: SYSTEM_CURSOR_NWSE_RESIZE
    of NeswResize: SYSTEM_CURSOR_NESW_RESIZE
    of EwResize: SYSTEM_CURSOR_EW_RESIZE
    of NsResize: SYSTEM_CURSOR_NS_RESIZE
    of NwResize: SYSTEM_CURSOR_NW_RESIZE
    of NResize: SYSTEM_CURSOR_N_RESIZE
    of NeResize: SYSTEM_CURSOR_NE_RESIZE
    of EResize: SYSTEM_CURSOR_E_RESIZE
    of SeResize: SYSTEM_CURSOR_SE_RESIZE
    of SResize: SYSTEM_CURSOR_S_RESIZE
    of SwResize: SYSTEM_CURSOR_SW_RESIZE
    of WResize: SYSTEM_CURSOR_W_RESIZE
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
    applyKind(CursorKind.Default)
    return
  let held = ui.dragCursorHeld()
  applyKind(if held.isSome: held.get else: ui.gui.runtime.currentCursor())

proc cursorPointerEntered*() =
  pointerOutside = false
  appliedValid = false

proc cursorPointerLeft*() =
  pointerOutside = true
  if cursorsActive: applyKind(CursorKind.Default)

proc destroyCursors*() =
  if not cursorsActive and not appliedValid: return
  cursorsActive = false
  pointerOutside = false
  appliedValid = false
  let fallback = getDefaultCursor()
  if fallback != nil and appliedKind != CursorKind.Default:
    discard setCursor(fallback)
  for kind in low(CursorKind) .. high(CursorKind):
    if cache[kind] != nil:
      destroyCursor(cache[kind])
      cache[kind] = nil
    tried[kind] = false
  appliedKind = CursorKind.Default

proc setNativeCursor*(kind: CursorKind) =
  applyKind(kind)
