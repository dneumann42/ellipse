## tab order / pointer targets come from previous frame, not the current one

proc beginFocusFrame(state: var FocusState) =
  state.current = @[]
  state.gained = WidgetId()
  state.activated = WidgetId()
  state.press = none(tuple[x, y: float32])

proc setFocus(state: var FocusState; id: WidgetId) =
  if state.id != id:
    state.id = id
    inc state.serial

proc focusedId*(): WidgetId =
  if activeLayout != nil: activeLayout[].focus.id else: WidgetId()

func focusedId*(state: LayoutState): WidgetId = state.focus.id

proc focused*(id: WidgetId): bool =
  id != WidgetId() and id == focusedId()

proc setFocus*(id: WidgetId) =
  if activeLayout != nil:
    activeLayout[].focus.setFocus(id)

proc blur*() = setFocus(WidgetId())

proc focusSerial*(): uint64 =
  if activeLayout != nil: activeLayout[].focus.serial else: 0'u64

proc gainedFocus*(id: WidgetId): bool =
  activeLayout != nil and id != WidgetId() and activeLayout[].focus.gained == id

proc keyActivated*(id: WidgetId): bool =
  focused(id) and activeLayout[].focus.activated == id

proc moveFocus(state: var LayoutState; direction: int) =
  var ranked: seq[FocusEntry]
  for entry in state.focus.completed:
    if state.surfaceOf(entry.id) != state.keyboardSurface: continue
    if entry.tabIndex > 0:
      var at = ranked.len
      while at > 0 and ranked[at - 1].tabIndex > entry.tabIndex:
        dec at
      ranked.insert(entry, at)
  for entry in state.focus.completed:
    if entry.tabIndex == 0 and state.surfaceOf(entry.id) == state.keyboardSurface:
      ranked.add entry
  if ranked.len == 0: return
  for i, entry in ranked:
    if entry.id == state.focus.id:
      state.focus.setFocus(ranked[(i + direction + ranked.len) mod ranked.len].id)
      return
  state.focus.setFocus(if direction > 0: ranked[0].id else: ranked[^1].id)

proc selectFocusSurface*(state: var LayoutState; surface: WidgetId) =
  if state.keyboardSurface == surface: return
  if state.focus.id != WidgetId() and state.surfaceOf(state.focus.id) == state.keyboardSurface:
    state.surfaceFocus[state.keyboardSurface] = state.focus.id
  state.keyboardSurface = surface
  if state.focus.id != WidgetId() and state.surfaceOf(state.focus.id) == surface: return
  let remembered = state.surfaceFocus.getOrDefault(surface)
  state.focus.setFocus(WidgetId())
  if remembered != WidgetId() and state.resolved.hasKey(remembered) and
      state.surfaceOf(remembered) == surface:
    state.focus.setFocus(remembered)
  else:
    state.moveFocus(1)

proc focusNext*() =
  if activeLayout != nil: activeLayout[].moveFocus(1)

proc focusPrev*() =
  if activeLayout != nil: activeLayout[].moveFocus(-1)

proc applyFocusInput*(state: var LayoutState; inputs: openArray[FocusInput]) =
  ## must run after beginFrame, before widgets are declared
  for input in inputs:
    case input
    of FocusNext: state.moveFocus(1)
    of FocusPrevious: state.moveFocus(-1)
    of FocusActivate:
      if state.surfaceOf(state.focus.id) == state.keyboardSurface:
        state.focus.activated = state.focus.id

proc focusPress*(state: var LayoutState; x, y: float32) =
  ## after beginFrame; coords are layout coords
  state.focus.press = some((x, y))

proc pointerOver(state: LayoutState; id: WidgetId): bool =
  if state.focus.press.isNone or not state.resolved.hasKey(id): return false
  let (x, y) = state.focus.press.get
  if state.occluded(id, x, y): return false
  let bounds = state.resolved[id]
  x >= bounds.x and x < bounds.x + bounds.w and
    y >= bounds.y and y < bounds.y + bounds.h

proc registerFocus*(id: WidgetId; tabIndex = 0;
                    inside = WidgetId(); inside2 = WidgetId()) =
  if activeLayout == nil or id == WidgetId(): return
  let state = activeLayout
  let focus = addr state[].focus
  for entry in focus[].current:
    if entry.id == id: return
  focus[].current.add (id, tabIndex)
  if focus[].press.isSome:
    if state[].pointerOver(id):
      focus[].setFocus(id)
    elif focused(id) and not (state[].pointerOver(inside) or state[].pointerOver(inside2)):
      blur()
  if focused(id) and focus[].seenSerial != focus[].serial:
    focus[].gained = id
    focus[].seenSerial = focus[].serial

proc finishFocusFrame(state: var LayoutState) =
  state.focus.completed = state.focus.current
  if state.focus.id == WidgetId(): return
  for entry in state.focus.completed:
    if entry.id == state.focus.id and state.resolved.hasKey(entry.id):
      return
  state.focus.setFocus(WidgetId())
